#!/usr/bin/env bash
# What this repository takes over from the chart that the library comes from, made again from the public source:
# the values files and the moved tests of tests/fixture-app and tests/suites (byte for byte), their count of cases,
# and the reference renders in tests/reference. Run it after a change of the lists below; `git status` then shows
# every difference.
#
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
rm -rf tests/rule-tests tests/crds
cp -R "${chart}/tests/rules" tests/rule-tests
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
