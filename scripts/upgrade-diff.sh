#!/usr/bin/env bash
# What an upgrade of a chart would break: a removed or renamed object, or a changed selector, label or claim
# template, between a baseline and this checkout. The chart is app-lib, tenant, secret-store or deletion-guard. For app-lib the object
# of the fixture's own.yaml is the project's and not counted.
#
# For tenant, secret-store and deletion-guard read below: app-lib stands for the chart, its tag is <chart>-v<version>, its rows and
# references are in tests/<chart>/reference, and the values files of a row are paths from the root of the repository.
#
# The baseline is the last release of app-lib (its tag app-lib-v<version>): the released library against this one,
# with the fixture and rows of the release and, again, with the current ones. Before the first release it is
# tests/reference of the base commit: in a pull request the event's base, on a push the first parent, else the
# merge-base with origin/main. A base commit without tests/reference is accepted only if it renders no object.
#
# A break is red, unless it is meant: app-lib/Chart.yaml and .release-please-manifest.json hold a new major version, or
# it is marked as breaking. In a pull request the mark is "!" in its title (the squash merge keeps nothing else), or on
# a commit that the base already has since the release; elsewhere on a commit since the baseline.
#
# Usage: upgrade-diff.sh CHART   tenant, secret-store or deletion-guard: its folder. app-lib: a chart that uses this checkout's library
#                                in its charts/app-lib, with the values files that the rows of
#                                tests/reference/renders.tsv name (scripts/chart-tests.sh)
# Env: HELM (default helm); GITHUB_EVENT_NAME and GITHUB_EVENT_PATH, as GitHub Actions sets them; yq and git from PATH.
# Exit codes: 0 nothing breaks, or a break that is meant; 1 something breaks, or there is no baseline; 2 misuse.
set -Eeuo pipefail

HELM="${HELM:-helm}"
name=""
if [[ $# == 1 && -d "$1/charts/app-lib" ]]; then
  name=app-lib
elif [[ $# == 1 && -f "$1/Chart.yaml" ]]; then
  name="$(basename "$(cd "$1" && pwd)")"
fi
[[ "${name}" == app-lib || "${name}" == tenant || "${name}" == secret-store || "${name}" == deletion-guard ]] || {
  echo "usage: upgrade-diff.sh CHART (a chart with charts/app-lib, or the folder tenant, secret-store or deletion-guard)" >&2
  exit 2
}
chart="$(cd "$1" && pwd)"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

fail() {
  echo "upgrade-diff: $*" >&2
  exit 1
}

# Where the chart's rows and references are, and where the values files of a row start: app-lib's below the assembled
# chart, the others' from the root of the repository (or of the release's files).
refs=tests/reference
[[ "${name}" == app-lib ]] || refs="tests/${name}/reference"
values_root=""
# render CHART OUT FILE...: one row.
render() {
  local dir="$1" out="$2" file args=()
  shift 2
  for file in "$@"; do args+=(-f "${values_root:-${dir}}/${file}"); done
  "${HELM}" template svc "${dir}" --namespace app --kube-version 1.34.0 "${args[@]}" >"${out}"
}

# shape FILE: of each object, what an upgrade must not change, one line each: object, field, value. The label with the
# chart's version and the suffix of a Job named by its checksum change by design.
# A "---" without a "# Source:" line behind it, as Helm 3 prints, belongs to the template before it.
# A reference of plain manifests has no such line at all: every object of it counts.
shape() {
  awk 'BEGIN { on = 1 } /^---$/ { if (on) print; next } /^# Source: / { on = $3 !~ /\/own\.yaml$/; if (on) print "---" } on' "$1" | yq e -r '
    select(.kind != null)
    | ((.apiVersion | split("/") | .[0]) + " " + .kind + " " + (.metadata.namespace // "-") + "/" + .metadata.name) as $id
    | {
        "labels": (.metadata.labels // {}),
        "podLabels": (.spec.template.metadata.labels // .spec.jobTemplate.spec.template.metadata.labels // {}),
        "selector": (.spec.selector // .spec.podSelector // .spec.scaleTargetRef // null),
        "claims": (.spec.volumeClaimTemplates // (select(.kind == "PersistentVolumeClaim") | .spec) // null),
        "serviceName": (.spec.serviceName // null)
      }
    | del(.. | select(tag == "!!map") | ."helm.sh/chart")
    | to_entries | .[]
    | $id + "	" + .key + "	" + (.value | sort_keys(..) | to_json(0))
  ' - | sed -E 's/^([^\t]* Job [^\t]*-migrate-)c[0-9a-f]{8}\t/\1c*\t/' | LC_ALL=C sort -u
}

# breaks NAME BEFORE AFTER: add to ${tmp}/broken what the render AFTER breaks of the render BEFORE.
breaks() {
  shape "$2" >"${tmp}/before.shape"
  shape "$3" >"${tmp}/after.shape"
  [[ -s "${tmp}/before.shape" ]] || fail "no baseline: $1 holds no object"
  [[ -s "${tmp}/after.shape" ]] || fail "$1: the new render holds no object"
  awk -F'\t' 'NR == FNR { new[$1 FS $2] = $3; there[$1] = 1; next }
    !($1 in there) { print $1 ": removed or renamed"; next }
    new[$1 FS $2] != $3 { print $1 ": " $2 " changed" }' "${tmp}/after.shape" "${tmp}/before.shape" >>"${tmp}/broken"
}

# version_in: the chart's version in a release-please manifest on stdin.
version_in() {
  yq -p json -o yaml ".\"${name}\" // \"0.0.0\""
}

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || fail "no baseline: not a git checkout, so a release cannot be seen"
[[ "$(git rev-parse --is-shallow-repository)" == false ]] ||
  fail "no baseline: a shallow repository hides releases and commits (git fetch --unshallow --tags)"
title=""
case "${GITHUB_EVENT_NAME:-}" in
  pull_request)
    # Both are data of the event's file: the title is written by whoever opens the pull request.
    base="$(yq -p json -o yaml '.pull_request.base.sha' "${GITHUB_EVENT_PATH:?}")"
    title="$(yq -p json -o yaml '.pull_request.title' "${GITHUB_EVENT_PATH}")"
    ;;
  push) base="$(git rev-parse -q --verify 'HEAD^1')" || fail "no baseline: the pushed commit has no parent" ;;
  *) base="$(git merge-base HEAD origin/main)" || fail "no baseline: no merge-base with origin/main" ;;
esac
git cat-file -e "${base}^{commit}" 2>/dev/null || fail "no baseline: the base commit ${base} is not here"
tag="$(git -c versionsort.suffix=- tag --list "${name}-v*" --sort=-v:refname | head -n 1)"
released=0.0.0
if git cat-file -e "${base}:.release-please-manifest.json" 2>/dev/null; then
  released="$(git show "${base}:.release-please-manifest.json" | version_in)"
fi
[[ -n "${tag}" || "${released}" == 0.0.0 ]] ||
  fail "no baseline: the base commit's manifest names ${name} ${released}, and there is no tag ${name}-v*"
: >"${tmp}/broken"

if [[ -n "${tag}" && "${name}" != app-lib ]]; then
  baseline="${tag}"
  # A row own-* uses values that the release may not have: it is compared as a row of the release's own, below.
  rows="$(grep -v -e '^#' -e '^own-' "${refs}/renders.tsv" || true)"
  # The release's chart, rows and values, so that this change cannot alter what they render.
  old="${tmp}/release"
  mkdir -p "${old}"
  git archive "${tag}" "${name}" "tests/${name}" | tar -x -C "${old}"
  old_rows="$(grep -v '^#' "${old}/${refs}/renders.tsv" || true)"
  [[ -n "${old_rows}" ]] || fail "no baseline: ${refs}/renders.tsv of ${tag} has no row"
  values_root="${old}"
  while IFS=$'\t' read -r row files; do
    read -r -a values <<<"${files:-}"
    render "${old}/${name}" "${tmp}/before" "${values[@]}"
    if render "${chart}" "${tmp}/after" "${values[@]}" 2>"${tmp}/error"; then
      breaks "${row} of ${tag}" "${tmp}/before" "${tmp}/after"
    else
      echo "${row} of ${tag}: the chart cannot render the release's values: $(head -n 3 "${tmp}/error" | tr '\n' ' ')" >>"${tmp}/broken"
    fi
  done <<<"${old_rows}"
  values_root="${PWD}"
  cp -R "${old}/${name}" "${tmp}/released"
elif [[ -n "${tag}" ]]; then
  baseline="${tag}"
  rows="$(grep -v '^#' tests/reference/renders.tsv || true)"
  # The release's own test chart and rows, so that this change cannot alter what they render.
  old="${tmp}/release"
  mkdir -p "${old}/chart"
  git archive "${tag}" app-lib tests/fixture-app tests/fixture-thin tests/reference/renders.tsv | tar -x -C "${old}"
  cp -R "${old}/tests/fixture-app/." "${old}/chart/"
  rm -rf "${old}/chart/templates"
  mkdir -p "${old}/chart/templates" "${old}/chart/charts"
  cp "${old}"/tests/fixture-thin/templates/* "${old}/chart/templates/"
  own="${old}/tests/fixture-app/templates/own.yaml.tmpl"
  [[ ! -f "${own}" ]] || cp "${own}" "${old}/chart/templates/"
  for file in "${old}"/chart/templates/*.tmpl; do mv "${file}" "${file%.tmpl}"; done
  cp "${chart}/Chart.yaml" "${old}/chart/"
  cp -R "${old}/chart" "${old}/new"
  cp -R "${old}/app-lib" "${old}/chart/charts/"
  cp -R "${chart}/charts/app-lib" "${old}/new/charts/"
  old_rows="$(grep -v '^#' "${old}/tests/reference/renders.tsv" || true)"
  [[ -n "${old_rows}" ]] || fail "no baseline: tests/reference/renders.tsv of ${tag} has no row"
  while IFS=$'\t' read -r row files; do
    read -r -a values <<<"${files:-}"
    render "${old}/chart" "${tmp}/before" "${values[@]}"
    if render "${old}/new" "${tmp}/after" "${values[@]}" 2>"${tmp}/error"; then
      breaks "${row} of ${tag}" "${tmp}/before" "${tmp}/after"
    else
      echo "${row} of ${tag}: the library cannot render the release's fixture: $(head -n 3 "${tmp}/error" | tr '\n' ' ')" >>"${tmp}/broken"
    fi
  done <<<"${old_rows}"
  cp -R "${chart}" "${tmp}/released"
  rm -rf "${tmp}/released/charts/app-lib"
  cp -R "${old}/app-lib" "${tmp}/released/charts/"
else
  baseline="${refs} of the base commit ${base:0:7} (no release yet)"
  [[ "${name}" == app-lib ]] || values_root="${PWD}"
  if ! git cat-file -e "${base}:${refs}/renders.tsv" 2>/dev/null; then
    ! git grep -q apiVersion "${base}" -- "${name}/templates" ||
      fail "no baseline: the base commit ${base:0:7} has object templates and no ${refs}"
    echo "upgrade-diff: the base commit ${base:0:7} has no ${refs} and no object template: accepted, nothing to break"
    exit 0
  fi
  rows="$(git show "${base}:${refs}/renders.tsv" | grep -v '^#' || true)"
fi
[[ -n "${rows}" ]] || fail "no baseline: ${refs}/renders.tsv has no row"

while IFS=$'\t' read -r row files; do
  read -r -a values <<<"${files:-}"
  if [[ -n "${tag}" ]]; then
    render "${tmp}/released" "${tmp}/before" "${values[@]}"
  else
    git show "${base}:${refs}/${row}.render" 2>/dev/null |
      sed 's/^\( *checksum\/[^:]*: \)sha256 /\1/' >"${tmp}/before" && [[ -s "${tmp}/before" ]] ||
      fail "no baseline: ${refs}/${row}.render of the base commit is missing or empty"
  fi
  render "${chart}" "${tmp}/after" "${values[@]}"
  breaks "${row}" "${tmp}/before" "${tmp}/after"
done <<<"${rows}"

broken="$(LC_ALL=C sort -u "${tmp}/broken")"
if [[ -z "${broken}" ]]; then
  echo "upgrade-diff: against ${baseline}, no name, selector, label or claim template changed"
  exit 0
fi
printf '%s\n' "${broken}"
meant=""
if [[ -n "${tag}" ]]; then
  next="$(yq -r '.version' "${name}/Chart.yaml")"
  released="${tag#"${name}"-v}"
  if ((${next%%.*} > ${released%%.*})) && [[ "$(version_in <.release-please-manifest.json)" == "${next}" ]]; then
    meant="major version: ${name}/Chart.yaml and the manifest say ${next}"
  fi
fi
# What release-please takes for breaking: a "!" in the subject, or the footer.
until=HEAD
[[ "${GITHUB_EVENT_NAME:-}" != pull_request ]] || until="${base}"
mark='^[a-z]+(\([^)]*\))?!: '
if [[ -z "${meant}" && "${title}" =~ ${mark} ]]; then
  meant="the pull request's title is marked as breaking"
elif [[ -z "${meant}" && -n "$(git log --format=%h -E --grep='^[a-z]+(\([^)]*\))?!:' --grep='^BREAKING[ -]CHANGE: ' "${tag:-${base}}..${until}" -- "${name}")" ]]; then
  meant="a commit on ${name} since ${tag:-${base:0:7}} is marked as breaking"
fi
[[ -n "${meant}" ]] || fail "against ${baseline}, the changes above break an upgrade, and the next version is not a major one. If that is meant, put ! in the pull request's title (type(scope)!: ...)"
echo "upgrade-diff: against ${baseline}, the changes above break an upgrade; allowed: ${meant}"
