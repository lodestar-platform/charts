#!/usr/bin/env bash
# What this repository takes over from the public source, made again from it: for app-lib the values files and the
# moved tests of tests/fixture-app and tests/suites (byte for byte), their count of cases and the reference renders in
# tests/reference; for tenant the environments' values files in tenant/ci and what the source's bootstrap script
# prints, in tests/tenant/reference; for secret-store the store files and their CRD schema. Run it after a change of
# the lists below; `git status` then shows every difference.
#
# Needs yq (and helm, as named below).
# Usage: HELM3=<helm 3> HELM4=<helm 4> RENDER_COMPARE=<command> scripts/from-source.sh [SOURCE]
#   SOURCE: a checkout of the source at the commit below; without it the tag is cloned (network).
set -Eeuo pipefail

repo=https://github.com/lodestar-platform/fullstack_template.git
tag=v7.0.0
commit=9e42e3c3765202437748906f6a92d765359fa83b
# Every suite of the source whose template files are all named templates of the library.
suites=(alerts auth_proxy backend_extra_peers backup backup_network backup_verify dashboards db_secret_files environment_values
  external_secrets frontend_kind frontend_waf gateway gke_policies guards
  helm_test host_ip hsts identity ingress migration_name migration_secrets monitoring networkpolicy_gateway networkpolicy_ingress networkpolicy_tunnel notes_tls production_rules runtime_owners scrape
  schema security_invariants selectors slo spread tunnel waf workloads)
values=(ci/{identity,gateway-values,ingress-values,scan-iac,tunnel-values}.yaml values.{dev,local,preview,prod,qa}.yaml values.secret.yaml.example)

cd "$(dirname "${BASH_SOURCE[0]}")/.."
: "${HELM3:?set HELM3 to a Helm 3}" "${HELM4:?set HELM4 to a Helm 4}"
: "${RENDER_COMPARE:?set RENDER_COMPARE to the comparison of two renders (app-lib/README.md)}"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
source="${1:-}"
if [[ -z "${source}" ]]; then
  git clone --quiet --depth 1 --branch "${tag}" "${repo}" "${tmp}/source"
  source="${tmp}/source"
fi
[[ "$(git -C "${source}" rev-parse HEAD)" == "${commit}" ]] || {
  echo "from-source: ${source} is not at ${commit}" >&2
  exit 1
}
chart="${source}/charts/app"

for file in "${values[@]}"; do
  mkdir -p "tests/fixture-app/$(dirname "${file}")"
  cp "${chart}/${file}" "tests/fixture-app/${file}"
done

# The source's rule tests, and the CRD schemas of the kinds that the renders hold (kubeconform, scripts/chart-tests.sh).
# Not named tests/rules: the chart gate refuses that folder beside a library (it has no promtool step for one). The
# schemas lie flat, as <kind>-<version>.json.
# own-*: the rule tests of what the source does not have; they stay.
mkdir -p tests/rule-tests
find tests/rule-tests -type f ! -name 'own-*' -delete
cp -R "${chart}/tests/rules/." tests/rule-tests/
rm -rf tests/crds
mkdir tests/crds
for schema in external-secrets.io/externalsecret_v1 gateway.networking.k8s.io/httproute_v1 \
  monitoring.coreos.com/{prometheusrule,servicemonitor}_v1 monitoring.googleapis.com/{clusterrules,podmonitoring,rules}_v1 \
  networking.gke.io/{gcpbackendpolicy,healthcheckpolicy}_v1; do
  file="${schema##*/}"
  cp "${chart}/ci/crds/${schema}.json" "tests/crds/${file/_/-}.json"
done

# What the source has, by name. scripts/chart-tests.sh asks for each entry in the library, or in stays.tsv.
(
  cd "${chart}"
  export LC_ALL=C
  for file in templates/*.* templates/tests/*; do printf 'template\t%s\n' "${file#templates/}"; done
  grep -rhoE '\{\{-? *define "[^"]+"' templates | sed 's/.*define "chart\./helper\t/; s/"$//' | sort
  for file in tests/*_test.yaml; do printf 'suite\t%s\n' "${file#tests/}"; done
  find files dashboards -type f | sort | sed 's/^/file\t/'
  find tests/rules -type f | sort | sed 's/^/rules\t/'
) >tests/reference/source.tsv

mkdir -p tests/suites/__snapshot__
: >tests/reference/cases.tsv
for suite in "${suites[@]}"; do
  cp "${chart}/tests/${suite}_test.yaml" tests/suites/
  snapshot="${chart}/tests/__snapshot__/${suite}_test.yaml.snap"
  [[ ! -f "${snapshot}" ]] || cp "${snapshot}" tests/suites/__snapshot__/
  printf '%s_test.yaml\t%s\n' "${suite}" "$(grep -cE '^(  - |    )it:' "${chart}/tests/${suite}_test.yaml")" >>tests/reference/cases.tsv
done

# The schema is the project's file too, and Helm checks it before app-lib.init has merged a default. So the fixture's
# is the source's with what a project that depends on the library needs: the key app-lib that Helm adds, no "required"
# for a key with a default in the library, and "" as the written "off" of the migration Job's lifetime, of the dump's
# own age limit and of a key of the ExternalSecret (which null switches off too, as in the source). A null for a
# key that only the library sets arrives as null, where the source removes the key: the schema lets the one through
# that a moved test uses (edge.namespaceSelector).
# probe and probeFile are the test keys of own.yaml.
jq '.properties["app-lib"] = {type: "object"}
  | .properties.probe = {} | .properties.probeFile = {}
  | .properties.edge.properties.namespaceSelector |= {description, anyOf: [{"$ref": ."$ref"}, {type: "null"}]}
  | .properties.secrets.properties.externalSecret.then.required -= ["refreshInterval", "keys"]
  | .properties.secrets.properties.externalSecret.properties.secretStoreRef.required -= ["kind"]
  | .properties.migration.properties.ttlSecondsAfterFinished |=
      {description, anyOf: [{type: ["integer", "null"], minimum: 0}, {const: ""}]}
  | .properties.postgresql.properties.backup.properties.verifyMaxAgeHours |=
      {anyOf: [{type: ["integer", "null"], minimum: 1}, {const: ""}]}
  | .properties.secrets.properties.externalSecret.properties.keys.additionalProperties |=
      {anyOf: [., {enum: ["", null]}]}' \
  "${chart}/values.schema.json" >tests/fixture-app/values.schema.json

# NOTES.txt is the project's own file. The fixture's calls the library's helpers, after app-lib.init.
{
  printf '{{- include "app-lib.init" . -}}\n'
  sed 's/include "chart\./include "app-lib./g' "${chart}/templates/NOTES.txt"
} >tests/fixture-app/templates/NOTES.txt.tmpl

# One render for each row of renders.tsv. The values files are read from this repository, so that the extra ones
# apply to the source as well. Helm 3 and 4 print the same objects with other blank lines, so the render of Helm 4
# is kept for both; a second file is written only where the objects differ.
# The secret scan takes a bare hash on a line named secret for a key, though it is a hash of placeholders. So every
# checksum/... line is stored as "sha256 <hash>", and scripts/chart-tests.sh takes the word out before it compares.
shape='s/^\( *checksum\/[^:]*: \)\([0-9a-f]\{64\}\)$/\1sha256 \2/'
rm -f tests/reference/*.render
while IFS=$'\t' read -r name files; do
  [[ "${name}" != \#* ]] || continue
  args=()
  for file in ${files}; do args+=(-f "tests/fixture-app/${file}"); done
  for major in 3 4; do
    helm="HELM${major}"
    "${!helm}" template svc "${chart}" --namespace app --kube-version 1.34.0 "${args[@]}" >"${tmp}/${name}.${major}"
  done
  sed "${shape}" "${tmp}/${name}.4" >"tests/reference/${name}.render"
  status=0
  eval "${RENDER_COMPARE} \"\${tmp}/\${name}.3\" \"\${tmp}/\${name}.4\"" >/dev/null || status=$?
  case "${status}" in
    0) ;;
    1) sed "${shape}" "${tmp}/${name}.3" >"tests/reference/${name}.helm3.render" ;;
    *) exit "${status}" ;;
  esac
done <tests/reference/renders.tsv

# keep NAME: the render of Helm 4 (${tmp}/NAME.4) is the reference; a second file only where Helm 3 has other objects.
keep() {
  local out="$1" name="$2" status=0
  cp "${tmp}/${name}.4" "${out}/${name}.render"
  eval "${RENDER_COMPARE} \"\${tmp}/\${name}.3\" \"\${tmp}/\${name}.4\"" >/dev/null || status=$?
  case "${status}" in
    0) ;;
    1) cp "${tmp}/${name}.3" "${out}/${name}.helm3.render" ;;
    *) exit "${status}" ;;
  esac
}
for major in 3 4; do
  helm="HELM${major}"
  mkdir "${tmp}/bin${major}"
  ln -s "$(command -v "${!helm}")" "${tmp}/bin${major}/helm"
done

# tenant: the source's admin bootstrap.
bootstrap="${source}/infra/k8s/bootstrap"
mkdir -p tenant/ci tests/tenant/reference
# own-*: the rows of what the source does not have (the chart's own renders); they stay as they are.
find tests/tenant/reference -name '*.render' ! -name 'own-*' -delete
for env in dev local preview prod qa; do cp "${bootstrap}/values.${env}.yaml" "tenant/ci/${env}-values.yaml"; done
# The script of the source also prints objects of its app chart; they are app-lib's, not tenant's.
app="$(grep -oE -- '--show-only templates/[a-z-]+\.yaml' "${source}/scripts/k8s-bootstrap.sh" | awk '{print $2}' | LC_ALL=C sort -u)"
(
  cd "${bootstrap}"
  export LC_ALL=C
  for file in templates/*; do printf 'template\t%s\n' "${file#templates/}"; done
  grep -rhoE '\{\{-? *define "[^"]+"' templates | sed 's/.*define "bootstrap\./helper\t/; s/"$//' | sort
  for file in values*.yaml; do printf 'values\t%s\n' "${file}"; done
  while read -r file; do printf 'rendered\tapp/%s\n' "${file}"; done <<<"${app}"
) >tests/tenant/reference/source.tsv
# Each row is a call of the source's script: the environment of its ci/<env>-values.yaml, the release of
# ci/identity.yaml, and every further file as --values.
rows=0
while IFS=$'\t' read -r name files; do
  [[ "${name}" != \#* && "${name}" != own-* ]] || continue
  read -r -a values <<<"${files}"
  [[ "${values[0]}" == tenant/ci/identity.yaml && "${values[1]}" =~ ^tenant/ci/([a-z]+)-values\.yaml$ ]] || {
    echo "from-source: row ${name} starts with identity.yaml and an environment's file" >&2
    exit 1
  }
  args=("${BASH_REMATCH[1]}" --release "$(yq -r .release "${values[0]}")")
  for file in "${values[@]:2}"; do args+=(--values "${PWD}/${file}"); done
  for major in 3 4; do
    PATH="${tmp}/bin${major}:${PATH}" "${source}/scripts/k8s-bootstrap.sh" "${args[@]}" >"${tmp}/script"
    while read -r file; do
      [[ "${file}" == k8s-bootstrap/* ]] || grep -qxF "rendered"$'\t'"${file}" tests/tenant/reference/source.tsv || {
        echo "from-source: the script prints ${file}, which is in no list" >&2
        exit 1
      }
    done < <(awk '/^# Source: / { print $3 }' "${tmp}/script")
    awk '/^---$/ { on = 0; next } /^# Source: / { on = $3 ~ /^k8s-bootstrap\//; if (on) print "---\n" $0; next } on' \
      "${tmp}/script" >"${tmp}/${name}.${major}"
  done
  keep tests/tenant/reference "${name}"
  rows=$((rows + 1))
done <tests/tenant/reference/renders.tsv
((rows > 0))
# A refusal marked "source" is the source's own: its chart refuses the same, with the same words.
while IFS=$'\t' read -r name set want from; do
  [[ "${name}" != \#* && "${from}" == source ]] || continue
  for major in 3 4; do
    if out="$("${tmp}/bin${major}/helm" template bootstrap "${bootstrap}" --set release=svc --set "${set}" 2>&1)" ||
      ! grep -qiF -- "${want}" <<<"${out}"; then
      echo "from-source: refused ${name}: the source does not refuse it with \"${want}\"" >&2
      exit 1
    fi
  done
done <tests/tenant/reference/refused.tsv

# secret-store: the source's store files are the reference, as they are.
stores="${source}/deploy/external-secrets"
mkdir -p secret-store/ci/crds/external-secrets.io tests/secret-store/reference
# own-*: what the source does not have, as for tenant.
find tests/secret-store/reference -name '*.render' ! -name 'own-*' -delete
(
  cd "${stores}"
  export LC_ALL=C
  for file in *; do
    if [[ "${file}" == secretstore-*.yaml ]]; then printf 'store\t%s\n' "${file}"; else printf 'file\t%s\n' "${file}"; fi
  done
) >tests/secret-store/reference/source.tsv
for file in "${stores}"/secretstore-*.yaml; do
  name="${file##*/secretstore-}"
  cp "${file}" "tests/secret-store/reference/${name%.yaml}.render"
done
# edited KIND NAME OLD NEW...: the source's file of a kind with these lines changed, as an adopter would edit it.
edited() {
  local out="tests/secret-store/reference/$2.render"
  cp "${stores}/secretstore-$1.yaml" "${out}"
  shift 2
  while (($#)); do
    grep -qF -- "$1" "${out}" || {
      echo "from-source: the source's store has no line with $1" >&2
      exit 1
    }
    sed -i "s|$1|$2|" "${out}"
    shift 2
  done
}
edited openbao openbao-role 'role: app-your-service-name-dev' 'role: app-svc-qa'
edited openbao openbao-own 'https://openbao-active.openbao.svc:8200' 'https://bao.example.test:8200' \
  'name: openbao-ca' 'name: own-ca' 'key: ca.crt' 'key: root.crt' 'path: apps' 'path: secrets' \
  'mountPath: kubernetes' 'mountPath: k8s-qa' 'openbao]' 'bao]'
edited openbao openbao-http 'https://openbao-active.openbao.svc:8200' 'http://openbao.openbao.svc:8200' \
  'caProvider:' '' 'type: ConfigMap' '' 'name: openbao-ca' '' 'key: ca.crt' ''
edited infisical infisical-own 'hostAPI: https://app.infisical.com' 'hostAPI: https://infisical.example.test' \
  'projectSlug: your-infisical-project' 'projectSlug: svc-project' 'environmentSlug: dev' 'environmentSlug: qa' 'secretsPath: /' 'secretsPath: /svc'
chart_crds="${source}/charts/app/ci/crds"
cp "${chart_crds}/external-secrets.io/secretstore_v1.json" secret-store/ci/crds/external-secrets.io/
{
  grep '^#' "${chart_crds}/sources.tsv"
  awk -F'\t' -v OFS='\t' '$1 == "external-secrets" { $5 = "SecretStore"; print }' "${chart_crds}/sources.tsv"
} >secret-store/ci/crds/sources.tsv
