#!/usr/bin/env bats
# -----------------------------------------------------------------------------
# use-a-library.bats: the example in docs/use-a-library.md renders with the library of this commit, as it stands in the
# guide. Offline: the library is packaged from its folder.
# -----------------------------------------------------------------------------

bats_require_minimum_version 1.5.0

# example NAME: the block below the guide's marker of that name
example() {
  awk -v mark="<!-- example:$1 -->" '$0 == mark {on = 1; next} on && /^```yaml$/ {in_block = 1; next} in_block && /^```$/ {exit} in_block' "${GUIDE}"
}

setup() {
  ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  HELM="${HELM:-helm}"
  GUIDE="${ROOT}/docs/use-a-library.md"
  APP="${BATS_TEST_TMPDIR}/app"
  mkdir -p "${APP}/templates" "${APP}/charts"
  "${HELM}" package "${ROOT}/app-lib" -d "${APP}/charts" >/dev/null
  version="$(yq -r .version "${ROOT}/app-lib/Chart.yaml")"
  printf 'apiVersion: v2\nname: my-service\nversion: 0.1.0\ndependencies:\n  - {name: app-lib, version: %s, repository: "oci://ghcr.io/lodestar-platform/charts"}\n' "${version}" >"${APP}/Chart.yaml"
  # the one line of the guide, and its example of the values
  grep -xF '{{ include "app-lib.all" . }}' "${GUIDE}" >"${APP}/templates/app.yaml"
  example values >"${APP}/values.yaml"
  example identity >"${BATS_TEST_TMPDIR}/identity.yaml"
}

@test "the guide's example renders a backend, its database and no frontend" {
  [ -s "${APP}/values.yaml" ]
  run --separate-stderr "${HELM}" template my-service "${APP}"
  [ "${status}" -eq 0 ] || { echo "${stderr}"; false; }
  kinds="$(yq -N -r '.kind + "/" + .metadata.name' <<<"${output}")"
  echo "${kinds}"
  [ "$(grep -c '^Deployment/' <<<"${kinds}")" -eq 1 ]
  [ "$(grep -c '^StatefulSet/' <<<"${kinds}")" -eq 1 ]
  [ "$(grep -c '^NetworkPolicy/' <<<"${kinds}")" -ge 1 ]
  [ "$(grep -c '^ExternalSecret/' <<<"${kinds}")" -ge 1 ]
  # the names the guide lists, and no password in a Secret of the chart
  keys="$(yq -N -r 'select(.kind == "ExternalSecret") | .spec.data[].remoteRef.key' <<<"${output}" | sort -u | tr '\n' ' ')"
  [ "${keys}" = "my-service-db-password my-service-db-user my-service-stats-pass " ]
  [ "$(yq -N -r 'select(.kind == "Secret") | (.stringData // .data) | keys | .[]' <<<"${output}" | sort | tr '\n' ' ')" = "database username " ]
  grep -q 'ghcr.io/you/my-service-backend:0.1.0' <<<"${output}"
}

@test "without the line of the guide the library renders nothing, as the guide says" {
  rm "${APP}/templates/app.yaml"
  run --separate-stderr "${HELM}" template my-service "${APP}"
  [ "${status}" -eq 0 ]
  [ -z "$(yq -N -r '.kind // ""' <<<"${output}" | tr -d '[:space:]')" ]
}

@test "with the guide's placeholder for CI every image of the example has a digest" {
  [ -s "${BATS_TEST_TMPDIR}/identity.yaml" ]
  run --separate-stderr "${HELM}" template my-service "${APP}" -f "${BATS_TEST_TMPDIR}/identity.yaml"
  [ "${status}" -eq 0 ]
  images="$(yq -N -r '.. | select(tag == "!!map" and has("image")) | .image' <<<"${output}" | sort -u)"
  echo "${images}"
  [ "$(grep -c . <<<"${images}")" -ge 2 ]
  [ "$(grep -cvE '@sha256:[0-9a-f]{64}$' <<<"${images}")" -eq 0 ]
}
