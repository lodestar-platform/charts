#!/bin/sh
# Takes back every approval that is older than one hour, or whose time is missing or cannot be read.
# Env: KINDS "group/version/resource ...", DEPLOYMENTS "namespace/name ...", NAMESPACE_LABEL (may be empty).
set -euf

api=https://kubernetes.default.svc
account=/var/run/secrets/kubernetes.io/serviceaccount
prefix=lodestar-platform.github.io
nl='
'
: "${KINDS?set by the chart}" "${DEPLOYMENTS?set by the chart}"
open=0
taken=0
failed=0

# call METHOD URL [CURL_ARG...]: prints the body and, on a last line, the HTTP code. The token is not an argument.
call() {
  method="$1"
  url="$2"
  shift 2
  printf 'Authorization: Bearer %s' "$(cat "${account}/token")" |
    curl -sS --max-time 30 --cacert "${account}/ca.crt" -H @- -X "${method}" "$@" -w '\n%{http_code}' "${api}${url}"
}

# approvals: of a PartialObjectMetadataList in YAML, a line "namespace|name|time" for each object with an approval
# annotation. The server's YAML has fixed indents; a value that is not on the key's line reads as no time.
approvals() {
  awk -v q="'" -v p="${prefix}/" '
    function value(line) { sub(/^[^:]*: */, "", line); gsub("^[\"" q "]|[\"" q "]$", "", line); return line }
    function flush() { if (found) print ns "|" name "|" at; ns = ""; name = ""; at = ""; found = 0; part = "" }
    /^- / { flush() }
    /^[a-zA-Z]/ { flush() }
    /^    [a-zA-Z]/ { part = $1 }
    /^    name: / { name = value($0) }
    /^    namespace: / { ns = value($0) }
    part == "annotations:" && index($0, "      " p "delete-approved:") == 1 { found = 1 }
    part == "annotations:" && index($0, "      " p "delete-approved-at:") == 1 { found = 1; at = value($0) }
    END { flush() }'
}

# expired TIME: true unless TIME is a time of the last hour (5 minutes ahead are the clock's).
expired() {
  case "$1" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) ;;
    *) return 0 ;;
  esac
  then="$(date -u -D '%Y-%m-%dT%H:%M:%SZ' -d "$1" +%s 2>/dev/null)" || return 0
  age=$(($(date -u +%s) - then))
  [ "${age}" -ge 3600 ] || [ "${age}" -lt -300 ]
}

# sweep GROUP/VERSION/RESOURCE NAMESPACE QUERY: the approvals of the objects that the list returns.
sweep() {
  resource="${1##*/}"
  group="${1%%/*}"
  version="${1#*/}"
  version="${version%/*}"
  base="/apis/${group}/${version}"
  [ -n "${group}" ] || base="/api/${version}"
  scope=""
  [ -z "$2" ] || scope="/namespaces/$2"
  if ! out="$(call GET "${base}${scope}/${resource}?$3" \
    -H 'Accept: application/yaml;as=PartialObjectMetadataList;g=meta.k8s.io;v=v1')"; then
    echo "deletion-guard: cannot list ${resource}" >&2
    failed=1
    return 0
  fi
  case "${out##*"${nl}"}" in
    200) ;;
    404) return 0 ;; # the kind is not installed
    *)
      echo "deletion-guard: cannot list ${resource}: HTTP ${out##*"${nl}"}" >&2
      failed=1
      return 0
      ;;
  esac
  rows="$(printf '%s\n' "${out%"${nl}"*}" | approvals)"
  while IFS='|' read -r ns name at; do
    [ -n "${name}" ] || continue
    open=$((open + 1))
    expired "${at}" || continue
    path="${base}/${resource}/${name}"
    [ -z "${ns}" ] || path="${base}/namespaces/${ns}/${resource}/${name}"
    if code="$(call PATCH "${path}" -o /dev/null -H 'Content-Type: application/merge-patch+json' \
      --data "{\"metadata\":{\"annotations\":{\"${prefix}/delete-approved\":null,\"${prefix}/delete-approved-at\":null}}}")" &&
      [ "${code##*"${nl}"}" = 200 ]; then
      taken=$((taken + 1))
      echo "deletion-guard: took back the approval of ${resource} ${ns:+${ns}/}${name}"
    else
      echo "deletion-guard: cannot take back the approval of ${resource} ${ns:+${ns}/}${name}" >&2
      failed=1
    fi
  done <<ROWS
${rows}
ROWS
}

for kind in ${KINDS}; do
  sweep "${kind}" "" "labelSelector=${prefix}%2Fprotected"
done
for deployment in ${DEPLOYMENTS}; do
  sweep apps/v1/deployments "${deployment%/*}" "fieldSelector=metadata.name%3D${deployment#*/}"
done
if [ -n "${NAMESPACE_LABEL}" ]; then
  sweep /v1/namespaces "" "labelSelector=$(printf '%s' "${NAMESPACE_LABEL}" | sed 's|/|%2F|g')"
fi

[ "${failed}" = 0 ] || exit 1
echo "deletion-guard: run ok, ${open} approvals seen, ${taken} taken back"
