#!/usr/bin/env bats
# scripts/upgrade-diff.sh, on a small library of its own in a temporary repository: what it takes for a breaking
# change, which baseline it takes, and when a breaking change is allowed.

setup() {
  export HELM_CONFIG_HOME="${BATS_TEST_TMPDIR}/h/config" HELM_CACHE_HOME="${BATS_TEST_TMPDIR}/h/cache"
  export HELM_DATA_HOME="${BATS_TEST_TMPDIR}/h/data"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.org GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.org
  # CI sets these for the run of this suite itself; each test names the event it means.
  unset GITHUB_EVENT_NAME GITHUB_EVENT_PATH
  R="${BATS_TEST_TMPDIR}/repo"
  C="${BATS_TEST_TMPDIR}/chart"
  mkdir -p "${R}/scripts" "${R}/app-lib/templates" "${R}/tests/reference" "${R}/tests/fixture-app" \
    "${R}/tests/fixture-thin/templates" "${R}/tests/fixture-app/templates"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata: {name: own}\n' >"${R}/tests/fixture-app/templates/own.yaml.tmpl"
  cp "${BATS_TEST_DIRNAME}/../../scripts/upgrade-diff.sh" "${R}/scripts/"
  printf 'apiVersion: v2\nname: app-lib\ntype: library\nversion: 1.2.0\n' >"${R}/app-lib/Chart.yaml"
  echo 'dbSuffix: db' >"${R}/app-lib/values.yaml"
  echo '{"app-lib": "0.0.0"}' >"${R}/.release-please-manifest.json"
  cat >"${R}/app-lib/templates/_all.tpl" <<'TPL'
{{- define "app-lib.all" -}}
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: db
  labels: {app: db, helm.sh/chart: app-{{ .Chart.Version }}}
spec:
  serviceName: db
  selector: {matchLabels: {app: db}}
  template:
    metadata: {labels: {app: db}}
    spec: {containers: [{name: db, image: "postgres:1"}]}
  volumeClaimTemplates:
    - metadata: {name: data}
      spec: {resources: {requests: {storage: 1Gi}}}
---
apiVersion: v1
kind: Namespace
metadata: {name: app-{{ .Values.dbSuffix | default (index .Values "app-lib").dbSuffix }}}
{{- if .Values.extra }}
---
apiVersion: v1
kind: ConfigMap
metadata: {name: extra-map}
{{- end }}
{{- end -}}
TPL
  echo '{}' >"${R}/tests/fixture-app/values.yaml"
  echo 'extra: true' >"${R}/tests/fixture-app/extra.yaml"
  echo '{{ include "app-lib.all" . }}' >"${R}/tests/fixture-thin/templates/app.yaml.tmpl"
  printf 'one\tvalues.yaml\ntwo\tvalues.yaml extra.yaml\n' >"${R}/tests/reference/renders.tsv"
  reference
  git -C "${R}" init -q -b main
  commit 'feat: first'
  git -C "${R}" update-ref refs/remotes/origin/main HEAD
  git -C "${R}" switch -q -c work
}

# assemble: the chart as scripts/chart-tests.sh puts it together, with the project's own object.
assemble() {
  rm -rf "${C}"
  mkdir -p "${C}/templates" "${C}/charts"
  printf 'apiVersion: v2\nname: app\nversion: 0.1.0\ndependencies:\n  - {name: app-lib, version: ">=0.0.0-0"}\n' >"${C}/Chart.yaml"
  cp "${R}"/tests/fixture-app/*.yaml "${C}/"
  cp "${R}/tests/fixture-thin/templates/app.yaml.tmpl" "${C}/templates/app.yaml"
  cp "${R}/tests/fixture-app/templates/own.yaml.tmpl" "${C}/templates/own.yaml"
  [[ -z "${OWN_NAME:-}" ]] || sed -i "s/name: own/name: ${OWN_NAME}/" "${C}/templates/own.yaml"
  cp -R "${R}/app-lib" "${C}/charts/"
}

# reference: the committed renders, made again from the working tree.
reference() {
  local name files file args
  assemble
  while IFS=$'\t' read -r name files; do
    args=()
    for file in ${files}; do args+=(-f "${C}/${file}"); done
    helm template svc "${C}" --namespace app "${args[@]}" >"${R}/tests/reference/${name}.render"
  done <"${R}/tests/reference/renders.tsv"
}

commit() {
  git -C "${R}" add -A
  git -C "${R}" commit -q --allow-empty -m "$1"
}

release() {
  git -C "${R}" tag "app-lib-v${1:-1.2.0}"
}

# change SED: edit the library's template.
change() { sed -i "$1" "${R}/app-lib/templates/_all.tpl"; }

# pull_request TITLE [BASE]: the event of a pull request, as GitHub writes it.
pull_request() {
  export GITHUB_EVENT_NAME=pull_request GITHUB_EVENT_PATH="${BATS_TEST_TMPDIR}/event.json"
  printf '{"pull_request": {"title": "%s", "base": {"sha": "%s"}}}\n' "$1" "$(git -C "${R}" rev-parse "${2:-main}")" \
    >"${GITHUB_EVENT_PATH}"
}

diff_() {
  assemble
  run bash "${R}/scripts/upgrade-diff.sh" "${C}"
}

# red WHAT: the run fails and says what.
red() {
  diff_
  echo "${output}"
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"$1"* ]]
}

# green [WHAT]: the run passes, and says it.
green() {
  diff_
  echo "${output}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"${1:-upgrade-diff:}"* ]]
}

rename() { change 's/^  name: db$/  name: database/'; }

@test "before a release the base commit's reference is the baseline: no change is green" {
  green "tests/reference"
}

@test "no baseline is red: a row of the base without its reference" {
  git -C "${R}" switch -q main
  rm "${R}/tests/reference/one.render"
  commit 'chore: lost'
  git -C "${R}" update-ref refs/remotes/origin/main HEAD
  red "no baseline"
}

@test "no baseline is red: the base has no row" {
  git -C "${R}" switch -q main
  : >"${R}/tests/reference/renders.tsv"
  commit 'chore: lost'
  git -C "${R}" update-ref refs/remotes/origin/main HEAD
  red "no baseline"
}

@test "no baseline is red: not a git repository, so a release could not be seen" {
  rm -rf "${R}/.git"
  red "no baseline"
}

@test "no baseline is red: no origin/main to take the base commit from" {
  git -C "${R}" update-ref -d refs/remotes/origin/main
  red "no baseline"
}

@test "a changed name is red" {
  rename
  red "StatefulSet -/db: removed or renamed"
}

@test "a changed selector is red" {
  change 's/matchLabels: {app: db}/matchLabels: {app: database}/'
  red "StatefulSet -/db: selector changed"
}

@test "a changed label is red" {
  change 's/labels: {app: db, /labels: {app: database, /'
  red "StatefulSet -/db: labels changed"
}

@test "a changed Pod label is red" {
  change 's/metadata: {labels: {app: db}}/metadata: {labels: {app: database}}/'
  red "StatefulSet -/db: podLabels changed"
}

@test "a changed claim template is red" {
  change 's/storage: 1Gi/storage: 2Gi/'
  red "StatefulSet -/db: claims changed"
}

@test "another image, the chart's version label and a new object are green" {
  change 's/postgres:1/postgres:2/'
  change 's/{{ .Chart.Version }}/9/'
  change 's/^{{- end -}}/---\napiVersion: v1\nkind: ConfigMap\nmetadata: {name: more}\n{{- end -}}/'
  green
}

@test "the project's own object does not count" {
  OWN_NAME=another green
}

@test "a library that renders nothing is red" {
  echo '{{- define "app-lib.all" -}}{{- end -}}' >"${R}/app-lib/templates/_all.tpl"
  rm "${R}/tests/fixture-thin/templates/app.yaml.tmpl"
  echo '{{ include "app-lib.all" . }}' >"${R}/tests/fixture-thin/templates/app.yaml.tmpl"
  red "holds no object"
}

@test "before a release a reference rewritten with the change is still red" {
  rename
  reference
  commit 'feat(app-lib): rename the database'"'"'s set'
  red "StatefulSet -/db: removed or renamed"
}

@test "on a push the baseline is the first parent" {
  rename
  reference
  commit 'feat(app-lib): rename'
  git -C "${R}" update-ref refs/remotes/origin/main HEAD
  export GITHUB_EVENT_NAME=push
  red "removed or renamed"
}

@test "in a pull request the baseline is the event's base commit" {
  rename
  reference
  commit 'feat(app-lib): rename'
  git -C "${R}" update-ref refs/remotes/origin/main HEAD
  pull_request 'feat: rename' HEAD~1
  red "removed or renamed"
}

# bare_base TEMPLATE: main has no tests/reference, and this as its library.
bare_base() {
  git -C "${R}" switch -q main
  cp "${R}/app-lib/templates/_all.tpl" "${BATS_TEST_TMPDIR}/all.tpl"
  echo "$1" >"${R}/app-lib/templates/_all.tpl"
  git -C "${R}" rm -q -r tests/reference
  commit 'chore: the frame'
  git -C "${R}" update-ref refs/remotes/origin/main HEAD
  git -C "${R}" switch -q -c change
  git -C "${R}" checkout -q work -- tests/reference
  cp "${BATS_TEST_TMPDIR}/all.tpl" "${R}/app-lib/templates/_all.tpl"
}

@test "a base without reference and without object templates is accepted, and said" {
  bare_base '{{- define "app-lib.all" -}}{{- end -}}'
  green "accepted"
}

@test "a base without reference whose templates render objects is red" {
  bare_base $'{{- define "app-lib.all" -}}\napiVersion: v1\nkind: Namespace\nmetadata: {name: a}\n{{- end -}}'
  red "no baseline"
}

@test "after a release the released library is the baseline, not the committed reference" {
  release
  : >"${R}/tests/reference/one.render"
  change 's/postgres:1/postgres:2/'
  green "app-lib-v1.2.0"
  change 's/storage: 1Gi/storage: 2Gi/'
  red "claims changed"
}

@test "a changed default with the old value written into the fixture is red: the release's fixture decides" {
  release
  sed -i 's/db$/data/' "${R}/app-lib/values.yaml"
  echo 'dbSuffix: db' >"${R}/tests/fixture-app/values.yaml"
  red "Namespace -/app-db: removed or renamed"
}

@test "a values file and its row taken out do not take the release's row out" {
  release
  change 's/name: extra-map/name: other-map/'
  rm "${R}/tests/fixture-app/extra.yaml"
  sed -i '/^two/d' "${R}/tests/reference/renders.tsv"
  red "ConfigMap -/extra-map: removed or renamed"
}

@test "a library that cannot render the release's fixture is red, unless the change is a breaking one" {
  release
  change 's/serviceName: db/serviceName: {{ required "set needed" .Values.needed }}/'
  echo 'needed: db' >"${R}/tests/fixture-app/values.yaml"
  red "cannot render"
  pull_request 'feat(app-lib)!: a value that must be set'
  green "allowed"
}

@test "a new major version may break when the manifest holds it too, and says what it breaks" {
  release
  sed -i 's/^version: .*/version: 2.0.0/' "${R}/app-lib/Chart.yaml"
  echo '{"app-lib": "2.0.0"}' >"${R}/.release-please-manifest.json"
  rename
  green "major"
  [[ "${output}" == *"removed or renamed"* ]]
}

@test "a major version in Chart.yaml alone does not count" {
  release
  sed -i 's/^version: .*/version: 2.0.0/' "${R}/app-lib/Chart.yaml"
  rename
  red "removed or renamed"
}

@test "a new minor version may not break" {
  release
  sed -i 's/^version: .*/version: 1.3.0/' "${R}/app-lib/Chart.yaml"
  echo '{"app-lib": "1.3.0"}' >"${R}/.release-please-manifest.json"
  rename
  red "removed or renamed"
}

@test "outside a pull request a commit marked breaking counts, also before a release" {
  rename
  commit 'feat(app-lib)!: rename the database'
  green "allowed"
}

@test "a footer BREAKING CHANGE counts too, a breaking commit elsewhere does not" {
  release
  echo x >"${R}/other"
  commit 'feat!: not the library'
  rename
  red "removed or renamed"
  commit $'feat(app-lib): rename\n\nBREAKING CHANGE: the database has another name'
  green "allowed"
}

@test "in a pull request a commit of the branch does not count, the squash merge loses it" {
  release
  rename
  commit 'feat(app-lib)!: rename the database'
  pull_request 'feat(app-lib): rename the database'
  red "title"
}

@test "in a pull request a title marked breaking counts, and is read as data" {
  rename
  commit 'feat(app-lib): rename'
  pull_request "feat(app-lib)!: rename \$(touch ${BATS_TEST_TMPDIR}/ran)"
  green "allowed"
  [ ! -e "${BATS_TEST_TMPDIR}/ran" ]
}

@test "in a pull request a breaking commit that is on the base already counts" {
  release
  git -C "${R}" switch -q main
  rename
  commit 'feat(app-lib)!: rename the database'
  git -C "${R}" switch -q -c next
  pull_request 'fix: something else'
  green "allowed"
}

@test "a shallow repository is red" {
  git clone -q --depth 1 "file://${R}" "${BATS_TEST_TMPDIR}/shallow"
  R="${BATS_TEST_TMPDIR}/shallow" red "shallow"
}

@test "a release that the manifest of the base names, without its tag, is red" {
  git -C "${R}" switch -q main
  echo '{"app-lib": "1.2.0"}' >"${R}/.release-please-manifest.json"
  commit 'chore: release'
  git -C "${R}" update-ref refs/remotes/origin/main HEAD
  red "no tag"
}

@test "the pull request of the first release is green: its manifest has a version, the base's has none yet" {
  echo '{"app-lib": "1.0.0"}' >"${R}/.release-please-manifest.json"
  sed -i 's/^version: .*/version: 1.0.0/' "${R}/app-lib/Chart.yaml"
  commit 'chore(main): release app-lib 1.0.0'
  pull_request 'chore(main): release app-lib 1.0.0'
  green
}

@test "on a push to main of the commit that carries the release's tag it runs and is green" {
  release
  commit 'docs: next'
  release 1.3.0
  export GITHUB_EVENT_NAME=push
  green "app-lib-v1.3.0"
}

# component: the repository holds a chart tenant with one row, its reference and, released, its own tag.
component() {
  mkdir -p "${R}/tenant/templates" "${R}/tests/tenant/reference"
  printf 'apiVersion: v2\nname: tenant\nversion: 1.2.0\n' >"${R}/tenant/Chart.yaml"
  echo 'space: app' >"${R}/tenant/values.yaml"
  printf 'apiVersion: v1\nkind: Namespace\nmetadata: {name: "{{ .Values.space }}"}\n' >"${R}/tenant/templates/namespace.yaml"
  echo '{}' >"${R}/tests/tenant/identity.yaml"
  printf 'one\ttests/tenant/identity.yaml\n' >"${R}/tests/tenant/reference/renders.tsv"
  helm template svc "${R}/tenant" --namespace app >"${R}/tests/tenant/reference/one.render"
  echo '{"app-lib": "0.0.0", "tenant": "0.0.0"}' >"${R}/.release-please-manifest.json"
  commit 'feat(tenant): first'
  git -C "${R}" update-ref refs/remotes/origin/main HEAD
}

component_diff() {
  run bash "${R}/scripts/upgrade-diff.sh" "${R}/tenant"
  echo "${output}"
}

@test "a chart that the base commit does not have is accepted, and said" {
  component
  git -C "${R}" update-ref refs/remotes/origin/main HEAD~1
  component_diff
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"accepted"* ]]
}

@test "before its release a component's reference of the base commit is the baseline" {
  component
  component_diff
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"tests/tenant/reference"* ]]
  echo 'space: other' >"${R}/tenant/values.yaml"
  component_diff
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Namespace -/app: removed or renamed"* ]]
}

@test "a component's baseline is its own tag, not another chart's" {
  component
  git -C "${R}" tag app-lib-v9.0.0
  component_diff
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"no release yet"* ]]
  git -C "${R}" tag tenant-v1.2.0
  echo 'space: other' >"${R}/tenant/values.yaml"
  component_diff
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"one of tenant-v1.2.0"* || "${output}" == *"against tenant-v1.2.0"* ]]
  [[ "${output}" == *"Namespace -/app: removed or renamed"* ]]
}

@test "a released component's own values decide, and a breaking commit of its folder allows the change" {
  component
  git -C "${R}" tag tenant-v1.2.0
  echo 'space: other' >"${R}/tenant/values.yaml"
  : >"${R}/tests/tenant/reference/one.render"
  component_diff
  [ "${status}" -eq 1 ]
  commit 'feat(tenant)!: another namespace'
  component_diff
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"a commit on tenant since tenant-v1.2.0"* ]]
}

# Helm 3 prints the later objects of a template behind a bare "---", without a "# Source:" line of their own.
helm3_like() {
  export HELM="${BATS_TEST_TMPDIR}/helm3-like"
  cat >"${HELM}" <<'SH'
#!/usr/bin/env bash
set -o pipefail
helm "$@" | awk '/^# Source: / { if ($0 == last) next; last = $0 } { print }'
SH
  chmod +x "${HELM}"
}

@test "Helm 3: the later objects of a template count, though no source line names them" {
  helm3_like
  green "tests/reference"
}

@test "Helm 3: after a release a later object that goes away is red" {
  release
  helm3_like
  change 's/extra-map/other-map/'
  red "v1 ConfigMap -/extra-map: removed or renamed"
}

@test "a reference of plain manifests, without source lines, is a baseline too" {
  component
  printf '# A comment.\napiVersion: v1\nkind: Namespace\nmetadata: {name: app}\n---\napiVersion: v1\nkind: Namespace\nmetadata: {name: app-db}\n' \
    >"${R}/tests/tenant/reference/one.render"
  printf -- '---\napiVersion: v1\nkind: Namespace\nmetadata: {name: app-db}\n' >>"${R}/tenant/templates/namespace.yaml"
  commit 'feat(tenant): a second namespace'
  git -C "${R}" update-ref refs/remotes/origin/main HEAD
  component_diff
  [ "${status}" -eq 0 ]
  sed -i 's/app-db/other-db/' "${R}/tenant/templates/namespace.yaml"
  component_diff
  [ "${status}" -eq 1 ]
  [[ "${output}" == *"Namespace -/app-db: removed or renamed"* ]]
  [[ "${output}" != *"Namespace -/app: removed"* ]]
}
