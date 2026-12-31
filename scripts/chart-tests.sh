#!/usr/bin/env bash
# The tests of one chart (make ci-chart-tests CHART=<folder>; without CHART: app-lib).
#
# tenant and secret-store are installed as they are: for every row of tests/<chart>/reference/renders.tsv the chart
# renders the same objects as the source did (scripts/from-source.sh), alone and as the dependency of another chart, and
# each row of refused.tsv is refused. tenant's rows own-* hold what the source does not have: their references are the
# chart's own renders, written again with helm template after a meant change. Its projects are proved on kind
# (scripts/tenant-kind.sh).
#
# app-lib is a library. A library renders only inside a chart that uses it, so
# each test chart is put together in a temporary folder with the library below its charts/: a committed dependency
# would have to be a signed package from a registry.
# The templates of the test charts are stored as *.tmpl: without their Chart.yaml the security scans would read them
# as manifests and report them as not scanned.
#
# deletion-guard was not moved from anywhere: tests/deletion-guard/reference holds its own renders, to be written again
# with helm template after a meant change. Its behaviour is proved on kind (scripts/deletion-guard-kind.sh).
#
# fixture-app has one template file for each object, under the source's file names; fixture-thin has the one
# app.yaml that a project has. For every row of tests/reference/renders.tsv, fixture-thin renders the same as
# fixture-app, and fixture-app renders the same objects as the source did (scripts/from-source.sh).
#
# Env: HELM (default helm): run once with Helm 3 and once with Helm 4. helm-unittest comes from HELM_PLUGINS.
#      RENDER_COMPARE: the comparison of two renders, as shell words (app-lib/README.md, Test).
#      promtool, yq and kubeconform come from PATH; K8S_OPENAPI_DIR: see below.
# The arguments of fail and the expected values are JSON, hence the single quotes.
set -Eeuo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
HELM="${HELM:-helm}"
chart_name="${CHART:-app-lib}"
# The template files of the source that are named templates of the library now.
moved=(validate-values namespace-app namespace-db rbac serviceaccount configmap
  secret externalsecret services backend-deployment frontend-deployment migration-job
  waf-proxy hpa pdb network-policy httproute ingress gke-policies tests/release-test
  db-secret database-external postgresql-statefulset db-network-policy pg-client-lib-configmap pg-backup-cronjob pg-backup-verify-configmap pg-backup-verify-cronjob
  servicemonitor podmonitoring prometheusrule gmp-rules gmp-cluster-rules dashboards)
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

fail() {
  echo "chart-tests: $*" >&2
  exit 1
}
[[ -n "${RENDER_COMPARE:-}" ]] ||
  fail "set RENDER_COMPARE='python3 -I <path>/scripts/render_compare.py', from a checkout of https://github.com/lodestar-platform/pipelines at v1.4.0 or later (it needs PyYAML)."

# left_over SOURCE_TSV STAYS_TSV HERE: nothing of the source is left over. Each row of SOURCE_TSV (made by
# from-source.sh) is here, as the function HERE says with the file or folder of an entry, or STAYS_TSV says why not.
# An entry there that is not needed is red too.
left_over() {
  local source="$1" stayfile="$2" here_of="$3" kind name here stays left
  left="$(
    while IFS=$'\t' read -r kind name; do
      here="$("${here_of}" "${kind}" "${name}")"
      stays="$(awk -F'\t' -v k="${kind}" -v n="${name}" '$1 == k && $2 == n && $3 != ""' "${stayfile}")"
      if [[ -n "${here}" && -e "${here}" ]]; then
        [[ -z "${stays}" ]] || echo "${kind} ${name}: in stays.tsv, but it is here"
      else
        [[ -n "${stays}" ]] || echo "${kind} ${name}: not here, and not in stays.tsv"
      fi
    done <"${source}"
    while IFS=$'\t' read -r kind name _; do
      grep -qxF "${kind}"$'\t'"${name}" "${source}" || echo "${kind} ${name}: in stays.tsv, but the source has none"
    done <"${stayfile}"
  )"
  [[ -s "${source}" && -z "${left}" ]] || fail "left over from the source: ${left:-${source} is empty}"
}

# same A B WHAT: the two renders hold the same objects. A render without an object fails too.
same() {
  local out
  out="$(eval "${RENDER_COMPARE} \"\$1\" \"\$2\"" 2>&1)" || fail "$3: ${out}"
}

# where KIND NAME: where an entry of the source of tenant or secret-store lies in this repository.
where() {
  case "$1" in
    template) echo "${chart_name}/templates/$2" ;;
    store) echo "${chart_name}/templates/${2#secretstore-}" ;;
    values) if [[ "$2" == values.yaml ]]; then echo "${chart_name}/$2"; else
      local env="${2#values.}"
      echo "${chart_name}/ci/${env%.yaml}-values.yaml"
    fi ;;
    helper) ! grep -rqF "define \"bootstrap.$2\"" "${chart_name}/templates" || echo "${chart_name}/templates" ;;
    file | rendered) ;;
    *) fail "tests/${chart_name}/reference/source.tsv: unknown kind $1" ;;
  esac
}

# The one difference of tenant from the source: each Namespace carries these two annotations, so that neither Helm nor
# Argo CD deletes it, and with it the database's data.
marks='{"argocd.argoproj.io/sync-options":"Prune=false,Delete=false","helm.sh/resource-policy":"keep"}'

# differs REFERENCE RENDER: fails and says why, unless the render holds the objects of the reference; for tenant, with
# exactly the two marks on every Namespace, no other annotation there, and no other difference.
differs() {
  local render="$2" wrong
  if [[ "${chart_name}" == tenant ]]; then
    wrong="$(marks="${marks}" yq ea -N 'select(.kind == "Namespace") |
      select((.metadata.annotations // {} | sort_keys(.) | to_json(0) | trim) != strenv(marks)) | .metadata.name' "${render}")" ||
      return 1
    if [[ -n "${wrong}" ]]; then
      echo "Namespace ${wrong//$'\n'/, }: its annotations are not exactly ${marks}"
      return 1
    fi
    yq ea 'with(select(.kind == "Namespace"); del(.metadata.annotations))' "${render}" >"${tmp}/unmarked" || return 1
    render="${tmp}/unmarked"
  fi
  eval "${RENDER_COMPARE} \"\$1\" \"\${render}\"" 2>&1
}

# equal REFERENCE RENDER: fails and says why, unless the render holds the objects of the reference.
equal() {
  eval "${RENDER_COMPARE} \"\$1\" \"\$2\"" 2>&1
}

# refuses_marks REFERENCE RENDER: a changed copy of a good render of tenant turns differs red, for the reason given.
refuses_marks() {
  local reference="$1" render="$2" edit want out count=0
  while IFS=$'\t' read -r edit want; do
    yq ea "${edit}" "${render}" >"${tmp}/changed"
    ! out="$(differs "${reference}" "${tmp}/changed")" || fail "the comparison does not see: ${edit}"
    [[ "${out}" == *"${want}"* ]] || fail "${edit}: red for another reason: ${out}"
    count=$((count + 1))
  done <<'CASES'
with(select(.kind == "Namespace"); del(.metadata.annotations."helm.sh/resource-policy"))	its annotations are not exactly
with(select(.kind == "Namespace"); del(.metadata.annotations."argocd.argoproj.io/sync-options"))	its annotations are not exactly
with(select(.kind == "Namespace"); .metadata.annotations."argocd.argoproj.io/sync-options" = "Prune=false")	its annotations are not exactly
with(select(.kind == "Namespace"); .metadata.annotations.extra = "1")	its annotations are not exactly
with(select(.kind == "Role"); .metadata.annotations."helm.sh/resource-policy" = "keep")	annotations
CASES
  ((count == 5)) || fail "${count} of 5 changed renders tried"
}

# below FOLDER FILE...: the render of the chart as the only dependency of another chart, as a project takes it: the
# values lie below the chart's name, and Helm adds `global` to them.
below() {
  local parent="$1" file args=()
  shift
  mkdir -p "${parent}/charts"
  cp -R "${chart_name}" "${parent}/charts/"
  name="${chart_name}" version="$(yq .version "${chart_name}/Chart.yaml")" yq -n '{"apiVersion": "v2", "name": "parent",
    "version": "0.0.0", "dependencies": [{"name": strenv(name), "version": strenv(version)}]}' >"${parent}/Chart.yaml"
  for file; do
    name="${chart_name}" yq '{strenv(name): .}' "${file}" >"${parent}/${#args[@]}.values"
    args+=(-f "${parent}/${#args[@]}.values")
  done
  "${HELM}" template svc "${parent}" --namespace app --kube-version 1.34.0 "${args[@]}"
}

# component: the tests of a chart that is installed as it is.
component() {
  local dir="${chart_name}" tests="tests/${chart_name}" major rows names name files file reference args paths objects=0 count=0
  local set want from out message found refused=0
  [[ -f "${dir}/Chart.yaml" ]] || fail "no chart ${dir}"
  major="$("${HELM}" version --template '{{.Version}}')"
  [[ "${major}" == v[34].* ]] || fail "unknown Helm version ${major}"
  # deletion-guard has no source: its references are its own renders.
  [[ "${chart_name}" == deletion-guard ]] ||
    left_over "${tests}/reference/source.tsv" "${tests}/reference/stays.tsv" where

  # Every values file is a row, every row has its reference and every reference its row.
  rows="$(grep -v '^#' "${tests}/reference/renders.tsv")"
  [[ -n "${rows}" ]] || fail "${tests}/reference/renders.tsv has no row"
  for file in "${dir}"/ci/*.yaml "${tests}"/values/*.yaml; do
    [[ ! -f "${file}" ]] || grep -qwF -- "${file}" <<<"${rows}" || fail "no row of renders.tsv renders ${file}"
  done
  names="$(cut -f1 <<<"${rows}")"
  for file in "${tests}"/reference/*.render; do
    name="$(basename "${file}" .render)"
    grep -qxF -- "${name%.helm3}" <<<"${names}" || fail "${file}: no row of renders.tsv names it"
  done

  : >"${tmp}/rendered"
  while IFS=$'\t' read -r name files; do
    args=()
    paths=()
    for file in ${files}; do
      args+=(-f "${file}")
      paths+=("${file}")
    done
    "${HELM}" template svc "${dir}" --namespace app --kube-version 1.34.0 "${args[@]}" >"${tmp}/${name}" ||
      fail "${name}: the chart does not render"
    cat "${tmp}/${name}" >>"${tmp}/rendered"
    reference="${tests}/reference/${name}.render"
    [[ "${major}" != v3.* || ! -f "${tests}/reference/${name}.helm3.render" ]] || reference="${tests}/reference/${name}.helm3.render"
    [[ -s "${reference}" ]] || fail "${name}: ${reference} is missing or empty"
    # A row own-* shows what the source does not have: its reference is the chart's own render, taken as it is.
    check=differs
    [[ "${name}" != own-* ]] || check=equal
    out="$("${check}" "${reference}" "${tmp}/${name}")" || fail "${name}: not the reference's objects: ${out}"
    [[ "${chart_name}" != tenant || -s "${tmp}/changed" ]] || refuses_marks "${reference}" "${tmp}/${name}"
    below "${tmp}/below-${name}" "${paths[@]}" >"${tmp}/${name}" || fail "${name}: the chart does not render below another chart"
    out="$("${check}" "${reference}" "${tmp}/${name}")" || fail "${name}, below another chart: ${out}"
    count="$(grep -c '^kind:' "${reference}")"
    objects=$((objects + count))
    echo "chart-tests: ${dir}, ${name}: ${count} objects of the reference, no difference"
  done <<<"${rows}"
  for file in "${dir}"/templates/*.yaml; do
    [[ "${file##*/}" == validate.yaml ]] || grep -qx "# Source: ${dir}/templates/${file##*/}" "${tmp}/rendered" ||
      fail "no row has an object of ${file}"
  done

  # What is refused: each row of refused.tsv fails with its message, and each message of the templates has a row.
  while IFS=$'\t' read -r name set want from; do
    [[ "${name}" != \#* ]] || continue
    ! out="$("${HELM}" template svc "${dir}" -f "${dir}/ci/identity.yaml" --set "${set}" 2>&1)" ||
      fail "refused ${name}: --set ${set} renders"
    grep -qiF -- "${want}" <<<"${out}" || fail "refused ${name}: not \"${want}\": ${out}"
    refused=$((refused + 1))
  done <"${tests}/reference/refused.tsv"
  ((refused > 0)) || fail "${tests}/reference/refused.tsv has no row"
  while IFS= read -r message; do
    found=""
    while IFS=$'\t' read -r _ _ want _; do
      [[ -z "${want}" || "${message}" != *"${want}"* ]] || found=1
    done <"${tests}/reference/refused.tsv"
    [[ -n "${found}" ]] || fail "no row of refused.tsv has the refusal: ${message}"
  done < <(grep -rhoE '(fail|required) "[^"]+"' "${dir}/templates" | sed -E 's/^[a-z]+ "(.*)"$/\1/' | LC_ALL=C sort -u)

  # No upgrade takes a project's object away.
  HELM="${HELM}" scripts/upgrade-diff.sh "${dir}" || fail "upgrade-diff (above)"
  echo "chart-tests: ${dir}: $(wc -l <<<"${rows}") rows compared with Helm ${major}, ${objects} objects, no difference; ${refused} refusals"
  echo "chart-tests: passed with Helm ${major}"
}

# Each kind that app-lib renders is one that the app's project allows, or Argo CD refuses the app's whole sync.
app_kinds() {
  local allowed held missing
  # Refused on purpose: namespaces.create and rbac.create stay off for a tenant, and ClusterRules is cluster-wide.
  local refused=$'/Namespace\nmonitoring.googleapis.com/ClusterRules\nrbac.authorization.k8s.io/Role\nrbac.authorization.k8s.io/RoleBinding'
  allowed="$(yq -N 'select(.kind == "AppProject" and .metadata.name != "*-base") | .spec.namespaceResourceWhitelist[] | .group + "/" + .kind' \
    tests/tenant/reference/own-projects.render | LC_ALL=C sort -u)"
  held="$(for file in tests/reference/*.render; do yq -N 'select(.kind != null) | .apiVersion + "/" + .kind' "${file}"; done |
    sed -E 's#^(.*)/[^/]*/([^/]*)$#\1/\2#; s#^v1/#/#' | LC_ALL=C sort -u)"
  [[ "$(wc -l <<<"${held}")" -gt 10 ]] || fail "tenant: no kinds of app-lib were read"
  missing="$(LC_ALL=C comm -13 <(echo "${allowed}") <(echo "${held}"))"
  [[ "${missing}" == "${refused}" ]] || fail "tenant: of app-lib's kinds the app's project refuses: ${missing//$'\n'/, }; meant are: ${refused//$'\n'/, }"
  echo "chart-tests: tenant: the app's project allows $(($(wc -l <<<"${held}") - 4)) kinds of app-lib and refuses the 4 meant ones"
}

case "${chart_name}" in
  app-lib) ;;
  tenant | secret-store | deletion-guard)
    component
    [[ "${chart_name}" != tenant ]] || app_kinds
    exit
    ;;
  *) fail "no tests for the chart ${chart_name}" ;;
esac

# chart NAME FROM...: a chart NAME in ${tmp} that uses the library, from the files of the folders FROM.
chart() {
  local dir="${tmp}/$1" from
  shift
  mkdir -p "${dir}/charts"
  for from in "$@"; do cp -R "${from}/." "${dir}/"; done
  for from in "${dir}"/templates/*.tmpl "${dir}"/templates/tests/*.tmpl; do [[ ! -f "${from}" ]] || mv "${from}" "${from%.tmpl}"; done
  [[ -f "${dir}/Chart.yaml" ]] ||
    printf 'apiVersion: v2\nname: %s\nversion: 0.1.0\n' "${dir##*/}" >"${dir}/Chart.yaml"
  printf 'dependencies:\n  - {name: app-lib, version: ">=0.0.0-0"}\n' >>"${dir}/Chart.yaml"
  cp -R app-lib "${dir}/charts/"
}

# Nothing of the source is left over (source.tsv; stays.tsv says why an entry stays with a project).
library() {
  case "$1" in
    template) if [[ "$2" == _helpers.tpl ]]; then echo app-lib/templates/_helpers.tpl; else
      local base="${2##*/}"
      echo "app-lib/templates/_${base%.*}.tpl"
    fi ;;
    suite) echo "tests/suites/$2" ;;
    file) echo "app-lib/$2" ;;
    rules) echo "tests/rule-tests/${2#tests/rules/}" ;;
    helper) ! grep -rqF "define \"app-lib.$2\"" app-lib/templates || echo app-lib/templates ;;
    *) fail "tests/reference/source.tsv: unknown kind $1" ;;
  esac
}
left_over tests/reference/source.tsv tests/reference/stays.tsv library

# The smallest user, with the library as it is released.
chart lib-user app-lib/tests/lib-user
"${HELM}" lint --quiet "${tmp}/lib-user"
grep -q 'name: lib-user' <<<"$("${HELM}" template t "${tmp}/lib-user")" || fail "lib-user: no object"

# The two test charts. Both are a chart app, as the source is: its name and versions reach the labels. fixture-thin
# is a project as it will be: the same values, own template and notes, and one app.yaml.
for name in fixture-app fixture-thin; do
  mkdir -p "${tmp}/${name}"
  printf 'apiVersion: v2\nname: app\nversion: 0.1.0\nappVersion: "1.0.0"\n' >"${tmp}/${name}/Chart.yaml"
done
chart fixture-app tests/fixture-app
chart fixture-thin tests/fixture-app tests/fixture-thin
want="$(printf '%s\n' "${moved[@]}" own | sort)"
got="$(cd "${tmp}/fixture-app/templates" && find . -name '*.yaml' | sed 's|^\./||; s|\.yaml$||' | sort)"
[[ "${got}" == "${want}" ]] || fail "fixture-app's templates are not the moved ones and own.yaml: ${got//$'\n'/ }"
for name in "${moved[@]}"; do rm "${tmp}/fixture-thin/templates/${name}.yaml"; done
suites=(tests/suites/*_test.yaml)
[[ -f "${suites[0]}" ]] || fail "no render test in tests/suites"

# only FILES...: of a render, the documents that come from these template files.
only() {
  awk -v files=" $* " '
    /^---$/ { on = 0; next }
    /^# Source: / { name = $3; sub(/^[^\/]*\/templates\//, "", name); sub(/\.yaml$/, "", name); on = index(files, " " name " ") > 0
      if (on) print "---" }
    on'
}

# unshape FILE: a stored reference with its hashes bare again, as helm prints them (scripts/from-source.sh).
unshape() {
  sed 's/^\( *checksum\/[^:]*: \)sha256 \([0-9a-f]\{64\}\)$/\1\2/' "$1"
}

# meant FILE...: the references with the one meant difference of app-lib from the source (patch). The source's three
# alerts of a service without Pods read kube_endpoint_address_available, which kube-state-metrics does not export by
# default, so they never fired. The library's read the replicas of the Deployments and of the StatefulSet.
meant() {
  sed -E \
    -e 's/kube_endpoint_address_available(\{[a-z_]+="[^"]*"), endpoint=("[^"]*-(backend|frontend)")\}/kube_deployment_status_replicas_available\1, deployment=\2}/' \
    -e 's/kube_endpoint_address_available(\{[a-z_]+="[^"]*"), endpoint=("[^"]*-postgresql")\}/kube_statefulset_status_replicas_ready\1, statefulset=\2}/' \
    -e 's/(Backend|Frontend) service has no ready endpoints/\1 has no available Pods/' \
    -e 's/(Backend|Frontend) service ([^ ]+) has 0 ready endpoints/Deployment \2 has 0 available replicas/' \
    -e 's/PostgreSQL has no ready endpoints/PostgreSQL has no ready Pods/' \
    -e 's/PostgreSQL service ([^ ]+) has 0 ready endpoints/StatefulSet \1 has 0 ready replicas/' \
    "$@"
}

# exact: of a render, the objects whose text must be the source's, byte for byte, and not only parse to the same: the
# rules (PromQL and annotations hold braces that a template would eat) and the dashboards. The label with the chart's
# version and the blank lines at the end of a document are left out.
exact() {
  only prometheusrule gmp-rules gmp-cluster-rules dashboards |
    awk '/^ *helm\.sh\/chart: / { next } /^$/ { blank = blank "\n"; next } /^---$/ { blank = "" } { printf "%s%s\n", blank, $0; blank = "" }'
}

# compare NAME FILE...: one row of renders.tsv, on both test charts.
compare() {
  local name="$1" file args=() dir reference="tests/reference/$1.render"
  shift
  for file in "$@"; do args+=(-f "${tmp}/fixture-app/${file}"); done
  for dir in fixture-app fixture-thin; do
    "${HELM}" template svc "${tmp}/${dir}" --namespace app --kube-version 1.34.0 "${args[@]}" >"${tmp}/${name}.${dir}"
  done
  same "${tmp}/${name}.fixture-app" "${tmp}/${name}.fixture-thin" "${name}: fixture-thin differs from fixture-app"
  [[ "${major}" != v3.* || ! -f "tests/reference/${name}.helm3.render" ]] || reference="tests/reference/${name}.helm3.render"
  unshape "${reference}" | meant | only "${moved[@]}" >"${tmp}/${name}.reference"
  # Every object but the project's own, so that one too many is seen as well.
  awk '/^---$/ { on = 0; next } /^# Source: / { on = $3 !~ /\/own\.yaml$/; if (on) print "---" } on' \
    "${tmp}/${name}.fixture-app" >"${tmp}/${name}.moved"
  same "${tmp}/${name}.reference" "${tmp}/${name}.moved" "${name}: not the source's objects"
  cmp -s <(meant "${reference}" | exact) <(exact <"${tmp}/${name}.fixture-app") ||
    fail "${name}: a rule or a dashboard is not the source's, byte for byte: $(diff <(meant "${reference}" | exact) <(exact <"${tmp}/${name}.fixture-app") | head -5)"
}

# The probes render the fixture without a values file, and validate-values refuses a release without a host.
host=(--set edge.hosts.root=a.example)
major="$("${HELM}" version --template '{{.Version}}')"
# Helm 3 honours a null in a chart's own values.yaml; Helm 4 drops it, so the library's default comes back.
# below and kept are what then stays of the two defaults that values.yaml nulls below app-lib:.
case "${major}" in
  v3.*) none=null below='' kept='' ;;
  v4.*) none='"library"' below='"below":"library",' kept='"below":1,' ;;
  *) fail "unknown Helm version ${major}" ;;
esac

# Every values file of the fixture is a row, and every row has its reference.
rows="$(grep -v '^#' tests/reference/renders.tsv)"
for file in tests/fixture-app/ci/*.yaml tests/fixture-app/values.*.yaml tests/fixture-app/extra/*.yaml; do
  grep -qwF -- "${file#tests/fixture-app/}" <<<"${rows}" || fail "no row of renders.tsv renders ${file}"
done
# The full schema, app-lib/values.full.schema.json, describes the merged values: what app-lib.init leaves. Helm does
# the merge, in a copy of fixture-thin whose one template prints it, and the check, in a chart that holds only the
# schema. The keys of own.yaml (probe, probeFile) are the fixture's, not the library's.
schema=app-lib/values.full.schema.json
[[ -f "${schema}" ]] || fail "no ${schema}"
mkdir "${tmp}/checker"
cp -R "${tmp}/fixture-thin" "${tmp}/dump"
rm -rf "${tmp}/dump/templates"
mkdir "${tmp}/dump/templates"
printf '{{- include "app-lib.init" . -}}\nmerged: {{ omit .Values "app-lib" "probe" "probeFile" | toJson }}\n' \
  >"${tmp}/dump/templates/dump.yaml"
printf 'apiVersion: v2\nname: merged-values\nversion: 0.1.0\n' >"${tmp}/checker/Chart.yaml"
cp "${schema}" "${tmp}/checker/values.schema.json"

# valid FILE: Helm checks the values of FILE against the full schema, and says what it refuses.
valid() {
  "${HELM}" template v "${tmp}/checker" -f "$1" 2>&1
}

# merged NAME FILE...: the merged values of one row, in ${tmp}/NAME.merged.
merged() {
  local name="$1" file out args=()
  shift
  for file in "$@"; do args+=(-f "${tmp}/fixture-app/${file}"); done
  "${HELM}" template v "${tmp}/dump" "${args[@]}" | sed -n 's/^merged: //p' >"${tmp}/${name}.merged"
  [[ -s "${tmp}/${name}.merged" ]] || fail "${name}: no merged values"
  out="$(valid "${tmp}/${name}.merged")" || fail "${name}: the full schema refuses the merged values: ${out}"
}

export major tmp HELM RENDER_COMPARE
export -f compare merged valid same only exact meant unshape fail
# moved is an array, which a function cannot inherit: it goes as text.
export moved_list="${moved[*]}"
# The text in single quotes is the program of each process.
# shellcheck disable=SC2016
xargs -d '\n' -P 4 -I {} bash -Eeuo pipefail -c 'read -r -a moved <<<"${moved_list}"; read -r -a row <<<"$1"; compare "${row[@]}"; merged "${row[@]}"' _ {} <<<"${rows}" ||
  fail "a render differs, or its merged values are refused (above)"
# The check is not an empty one: each of these changes to the merged values of dev is refused, and named.
count=0
while IFS=$'\t' read -r edit want; do
  yq -o json "${edit}" "${tmp}/dev.merged" >"${tmp}/changed.merged"
  ! out="$(valid "${tmp}/changed.merged")" || fail "the full schema does not see: ${edit}"
  [[ "${out}" == *"${want}"* ]] || fail "${edit}: refused for another reason: ${out}"
  count=$((count + 1))
done <<'CASES'
.rollout.typo = 1	additional properties 'typo' not allowed
.rollout.minReadySeconds = "soon"	/rollout/minReadySeconds
del(.secrets.externalSecret.refreshInterval) | .secrets.externalSecret.enabled = true	missing property 'refreshInterval'
CASES
((count == 3)) || fail "${count} of 3 changed values tried"
# Every top-level key of the library's defaults is in the full schema, and the other way round, but for the keys
# that only a project sets.
keys="$(yq -r 'keys | .[]' app-lib/values.yaml)"
project=(environment frontend fullnameOverride images nameOverride)
diff <(printf '%s\n' "${keys}" "${project[@]}" | LC_ALL=C sort) <(yq -r '.properties | keys | .[]' "${schema}" | LC_ALL=C sort) ||
  fail "${schema} and app-lib/values.yaml have other top-level keys (< expected, > in the schema)"
# The released package holds it, and no values.schema.json: Helm would apply that one to the almost empty
# values below the key app-lib.
"${HELM}" package app-lib --destination "${tmp}/package" >/dev/null
files="$(tar -tzf "${tmp}"/package/app-lib-*.tgz)"
grep -qx app-lib/values.full.schema.json <<<"${files}" || fail "the package has no values.full.schema.json"
! grep -qx app-lib/values.schema.json <<<"${files}" || fail "the package has a values.schema.json"
# A changed checksum in a stored reference turns the comparison red, through the shape it is stored in.
sed "s/^\( *checksum\/[^:]*: sha256 \)[0-9a-f]\{64\}$/\1$(printf '%064d' 0)/" tests/reference/local-secret.render >"${tmp}/changed.render"
unshape "${tmp}/changed.render" | only "${moved[@]}" >"${tmp}/changed.objects"
status=0
changed="$(eval "${RENDER_COMPARE} \"\${tmp}/changed.objects\" \"\${tmp}/local-secret.moved\"" 2>&1)" || status=$?
for name in config secret; do
  [[ "${status}" == 1 && "${changed}" == *"annotations[\"checksum/${name}\"]: changed"* ]] ||
    fail "a changed checksum/${name} is not seen (exit ${status}): ${changed}"
done

# No upgrade breaks a project: no name, selector, label or claim template changes without a major version.
HELM="${HELM}" scripts/upgrade-diff.sh "${tmp}/fixture-thin" || fail "upgrade-diff (above)"

[[ -n "$(cat tests/reference/*.render | exact)" ]] || fail "no reference render has a rule or a dashboard"

# The source's rule tests, on the rules that the library renders, in both flavours.
rules() {
  local flavour="$1" kinds="$2" dir="${tmp}/rules-$1" files
  shift 2
  mkdir -p "${dir}"
  "${HELM}" template svc "${tmp}/fixture-thin" --namespace app -f "${tmp}/fixture-thin/ci/identity.yaml" \
    --set monitoring.prometheusRule=true,monitoring.alerts.certificateExpiry.enabled=true "$@" >"${dir}/render.yaml"
  yq ea "[select(${kinds}) | .spec.groups[]] | {\"groups\": .}" "${dir}/render.yaml" >"${dir}/rules.yaml"
  [[ "$(yq '.groups | length' "${dir}/rules.yaml")" -gt 0 ]] || fail "rules, ${flavour}: the render has no rule group"
  promtool check rules "${dir}/rules.yaml" >"${dir}/check.log" 2>&1 || fail "rules, ${flavour}: $(cat "${dir}/check.log")"
  files=(tests/rule-tests/*.test.yaml)
  [[ ! -d "tests/rule-tests/${flavour}" ]] || files+=("tests/rule-tests/${flavour}"/*.test.yaml)
  cp "${files[@]}" "${dir}/"
  (cd "${dir}" && promtool test rules ./*.test.yaml) >"${dir}/test.log" 2>&1 || fail "rules, ${flavour}: $(cat "${dir}/test.log")"
  rule_runs=$((rule_runs + ${#files[@]}))
}
for tool in promtool yq kubeconform; do
  command -v "${tool}" >/dev/null || fail "${tool} is not on PATH (make tools)"
done
rule_runs=0
rules prometheus-operator '.kind == "PrometheusRule"'
rules gmp '.kind == "Rules" or .kind == "ClusterRules"' --set monitoring.flavour=gmp,monitoring.gmp.clusterRules.enabled=true
echo "chart-tests: the rules of both flavours pass promtool check and ${rule_runs} unit-test file runs"

# kubeconform, strict and offline, on every render, at each Kubernetes version that the shared CI pins a spec of. The
# spec and the generator of its schemas are those of the checkout of pipelines that RENDER_COMPARE is in (CI: the
# gate's own, which its chart job installs). The CRD schemas are the source's, in tests/crds.
eval "set -- ${RENDER_COMPARE}"
pipelines="${!#}"
pipelines="${pipelines%/scripts/render_compare.py}"
# kubeconform passes over a file whose name it does not know, so the renders get one; all objects must be counted.
mkdir "${tmp}/golden"
for render in "${tmp}"/*.fixture-thin; do cp "${render}" "${tmp}/golden/$(basename "${render}" .fixture-thin).yaml"; done
objects="$(cat "${tmp}"/golden/*.yaml | grep -c '^kind:')"
specs=("${K8S_OPENAPI_DIR:-${pipelines}/.tools/opt}"/k8s-openapi-*/k8s-openapi)
[[ -f "${specs[0]}" ]] || fail "no Kubernetes OpenAPI spec: set K8S_OPENAPI_DIR (app-lib/README.md, Test)"
for spec in "${specs[@]}"; do
  version="${spec%/k8s-openapi}"
  version="${version##*/k8s-openapi-}"
  python3 -I "${pipelines}/scripts/ci/kube_schemas.py" core "${spec}" "${tmp}/schemas/v${version}-standalone-strict" >/dev/null
  validate=(kubeconform -strict -summary -kubernetes-version "${version}"
    -schema-location "${tmp}/schemas/{{ .NormalizedKubernetesVersion }}-standalone{{ .StrictSuffix }}/{{ .ResourceKind }}{{ .KindSuffix }}.json"
    -schema-location "tests/crds/{{ .ResourceKind }}-{{ .ResourceAPIVersion }}.json")
  # An unknown field fails, in a core kind and in a custom one, and so does a kind without a schema.
  for canary in '{apiVersion: v1, kind: ConfigMap, metadata: {name: c}, unknownField: 1}' \
    '{apiVersion: gateway.networking.k8s.io/v1, kind: HTTPRoute, metadata: {name: r}, spec: {unknownField: 1}}' \
    '{apiVersion: example.test/v1, kind: Widget, metadata: {name: w}}'; do
    ! "${validate[@]}" - <<<"${canary}" >/dev/null 2>&1 || fail "kubeconform ${version}: validated ${canary}"
  done
  out="$("${validate[@]}" "${tmp}/golden" 2>&1)" || fail "kubeconform ${version}: ${out}"
  [[ "${out}" == *"Valid: ${objects}, Invalid: 0, Errors: 0, Skipped: 0"* ]] ||
    fail "kubeconform ${version}: not all ${objects} objects were validated: ${out}"
  echo "chart-tests: kubeconform, Kubernetes ${version}: ${out##*Summary: }"
done

# validate-values renders no object: it only refuses values, which its suites check.
for name in "${moved[@]}"; do
  [[ "${name}" != validate-values ]] || continue
  grep -qx "# Source: app/templates/${name}.yaml" tests/reference/*.render || fail "no reference render has an object of ${name}.yaml"
done
echo "chart-tests: $(wc -l <<<"${rows}") values files compared with Helm ${major}, $(cat "${tmp}"/*.reference | grep -c '^kind:') objects of the source, no difference"

# The moved tests are all there: each suite has the cases it had in the source.
cases=0
while IFS=$'\t' read -r suite count; do
  [[ "$(grep -cE '^(  - |    )it:' "tests/suites/${suite}")" == "${count}" ]] || fail "tests/suites/${suite}: not ${count} cases"
  cases=$((cases + count))
done <tests/reference/cases.tsv
((cases > 0)) || fail "tests/reference/cases.tsv names no case"
# The cases of the library's own suites, which the source does not have: init_test.yaml runs on both test charts,
# external_secrets_keys_test.yaml on fixture-app only, in a run of its own (below).
init_cases=3
keys_cases=6
# own_alerts_test.yaml runs on fixture-app, with the moved suites.
alerts_cases=2

# unittest CHART CASES ARGS...: all pass, and none is missing. Its test tool writes a missing snapshot and passes, so
# the snapshots must be the same afterwards.
unittest() {
  local dir="$1" count="$2" out
  shift 2
  out="$("${HELM}" unittest "$@" "${dir}" 2>&1)" || fail "${out}"
  grep -Eq "^Tests: +${count} passed, ${count} total" <<<"${out}" || fail "${dir##*/}: expected ${count} cases: ${out}"
  diff -r tests/suites/__snapshot__ "${dir}/tests/__snapshot__" ||
    fail "${dir##*/}: a snapshot was missing or has changed"
}

# global CHART EXPECTED-JSON HELM-ARGS...: the global values that the project's own template sees.
global() {
  local dir="$1" want="$2" out got
  shift 2
  out="$("${HELM}" template t "${dir}" "${host[@]}" --show-only templates/own.yaml "$@")"
  got="$(sed -n 's/^  global: //p' <<<"${out}")"
  want="\"${want//\"/\\\"}\""
  [[ "${got}" == "${want}" ]] || fail "${dir##*/} ${major} $*: expected ${want}, got ${got}"
}

# probe CHART EXPECTED-JSON HELM-ARGS...: the values that the project's own template sees.
probe() {
  local dir="$1" want="$2" out got
  shift 2
  out="$("${HELM}" template t "${dir}" "${host[@]}" --show-only templates/own.yaml "$@")"
  got="$(sed -n 's/^  probe: //p' <<<"${out}")"
  want="\"${want//\"/\\\"}\""
  [[ "${got}" == "${want}" ]] || fail "${dir##*/} ${major} $*: expected ${want}, got ${got}"
}

# refused CHART PATH: the render fails and names the file.
refused() {
  local out
  ! out="$("${HELM}" template t "$1" "${host[@]}" --set "probeFile=$2" 2>&1)" || fail "${1##*/}: $2 rendered"
  grep -qF "app-lib: no file $2 in the library, or it is empty" <<<"${out}" || fail "${1##*/}: $2: ${out}"
}

map='"map":{"below":1,"changed":2,"kept":1}'
rest="\"plain\":\"library\",\"set\":\"project\",\"text\":\"\",\"zero\":0"
for dir in "${tmp}/fixture-app" "${tmp}/fixture-thin"; do
  cat tests/library/values.yaml >>"${dir}/charts/app-lib/values.yaml"
  mkdir -p "${dir}/charts/app-lib/files" "${dir}/tests"
  echo 'a file of the library' >"${dir}/charts/app-lib/files/probe.txt"
  : >"${dir}/charts/app-lib/files/empty.txt"
  cp "${suites[@]}" "${dir}/tests/"
  cp -R tests/suites/__snapshot__ "${dir}/tests/"

  probe "${dir}" "{\"below\":\"library\",\"block\":{\"x\":1},\"emptied\":[],\"env\":\"library\",\"envSet\":\"project\",\"flag\":false,\"list\":[\"c\"],${map},\"none\":${none},${rest}}"
  # null in an environment file stays null, unless the project's values.yaml sets the key: then Helm removes the key
  # before any template runs, and the library's default comes back.
  probe "${dir}" "{\"below\":\"library\",\"block\":null,\"emptied\":[],\"env\":null,\"envSet\":\"library\",\"flag\":false,\"list\":[\"c\"],${map},\"none\":${none},${rest}}" \
    -f tests/library/env-null.yaml
  # null below app-lib: removes the default.
  probe "${dir}" "{\"block\":{\"x\":1},\"emptied\":[],\"env\":\"library\",\"envSet\":\"project\",\"flag\":false,\"list\":[\"c\"],\"map\":{\"changed\":2,\"kept\":1},\"none\":${none},${rest}}" \
    -f tests/library/below-null.yaml
  # The same in the chart's own values.yaml: Helm 3 removes the default, Helm 4 drops the null there too.
  cp "${dir}/values.yaml" "${tmp}/values.yaml"
  cat tests/library/below-null.yaml >>"${dir}/values.yaml"
  probe "${dir}" "{${below}\"block\":{\"x\":1},\"emptied\":[],\"env\":\"library\",\"envSet\":\"project\",\"flag\":false,\"list\":[\"c\"],\"map\":{${kept}\"changed\":2,\"kept\":1},\"none\":${none},${rest}}"
  cp "${tmp}/values.yaml" "${dir}/values.yaml"

  grep -qF 'file: "a file of the library\n"' <<<"$("${HELM}" template t "${dir}" "${host[@]}" --set probeFile=files/probe.txt)" ||
    fail "${dir##*/}: the library's file is not read"
  refused "${dir}" files/missing.txt
  refused "${dir}" files/empty.txt

  # The project's own dashboards join the library's, and one of the same name replaces it.
  boards() { "${HELM}" template svc "${dir}" "${host[@]}" --set monitoring.dashboards.enabled=true | yq 'select(.metadata.name == "svc-dashboards") | .data'; }
  want="$(boards | yq 'keys | length')"
  mkdir "${dir}/dashboards"
  echo '{"uid": "@uid@-own"}' >"${dir}/dashboards/own.json"
  echo '{"uid": "@uid@-mine"}' >"${dir}/dashboards/slo.json"
  got="$(boards | yq '[(keys | length), .["svc-own.json"], .["svc-slo.json"], (.["svc-service-red.json"] | contains("svc-red"))] | join(" ") | sub("\n"; "")')"
  [[ "${want}" -gt 1 && "${got}" == "$((want + 1)) {\"uid\": \"svc-own\"} {\"uid\": \"svc-mine\"} true" ]] || fail "${dir##*/}: the project's dashboards: ${want}, then ${got}"
  rm -r "${dir}/dashboards"

  # global: the library's default reaches a project that has no global, and the project's value wins.
  global "${dir}" '{"imagePullSecrets":[]}'
  global "${dir}" '{"imagePullSecrets":["mine"]}' --set 'global.imagePullSecrets[0]=mine'

  # "Off" is a written value: an empty text omits the finished Job's lifetime, as null does in the source.
  job="$("${HELM}" template t "${dir}" "${host[@]}")"
  grep -q '^  ttlSecondsAfterFinished: 86400$' <<<"${job}" || fail "${dir##*/}: no lifetime on the migration Job"
  job="$("${HELM}" template t "${dir}" "${host[@]}" --set-string migration.ttlSecondsAfterFinished=)"
  ! grep -q '^  ttlSecondsAfterFinished:' <<<"${job}" || fail "${dir##*/}: an empty text does not omit the Job's lifetime"

  # An empty text switches off a key of the ExternalSecret too.
  secret="$("${HELM}" template t "${dir}" "${host[@]}" --set secrets.externalSecret.enabled=true)"
  grep -q 'secretKey: DB_USER$' <<<"${secret}" || fail "${dir##*/}: no DB_USER in the ExternalSecret"
  secret="$("${HELM}" template t "${dir}" "${host[@]}" --set secrets.externalSecret.enabled=true --set-string secrets.externalSecret.keys.DB_USER=)"
  ! grep -q 'secretKey: DB_USER$' <<<"${secret}" || fail "${dir##*/}: an empty text does not switch off a key of the ExternalSecret"
done
# The moved suites name template files, which fixture-thin does not have.
# external_secrets_keys_test.yaml runs alone and without the schema: a project without a schema of its own meets the
# template's message, and the fixture's schema would answer first. Every other suite runs with the schema.
keys_suite=external_secrets_keys_test.yaml
mv "${tmp}/fixture-app/tests/${keys_suite}" "${tmp}/${keys_suite}"
unittest "${tmp}/fixture-app" $((cases + init_cases + alerts_cases))
mv "${tmp}/${keys_suite}" "${tmp}/fixture-app/tests/"
unittest "${tmp}/fixture-app" "${keys_cases}" --skip-schema-validation -f "tests/${keys_suite}"
unittest "${tmp}/fixture-thin" "${init_cases}" -f tests/init_test.yaml
echo "chart-tests: moved test cases: ${cases} in the source, ${cases} run"
echo "chart-tests: passed with Helm ${major}"
