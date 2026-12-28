#!/usr/bin/env bash
# Install the pinned toolchain into ./.tools (never system-wide, never through a piped installer).
#
# Usage: scripts/tools.sh [--dry-run] install [TOOL...]   mise (tools/pins.tsv), then the tools of mise.toml, or those named
#        scripts/tools.sh mise ARG...                     the pinned mise, with the settings below (a pin refresh runs `mise lock`)
#
# mise is downloaded and checked against its sha256; the tools come from `mise install --locked` (a sha256 per
# platform in mise.lock) and are linked into .tools/bin.
# Env (used to try it out): PINS, TOOLS_DIR.
# Exit codes: 0 done, 1 an error, 2 misuse; curl's own status when a download fails.
set -Eeuo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PINS="${PINS:-${REPO_ROOT}/tools/pins.tsv}"
TOOLS_DIR="${TOOLS_DIR:-${REPO_ROOT}/.tools}"
# "<tool in mise.toml> <executable>"; the executable is the name that `install` takes (a plugin: its own name).
MISE_TOOLS=(
  "aqua:rhysd/actionlint actionlint"
  "aqua:zizmorcore/zizmor zizmor"
  "aqua:gitleaks/gitleaks gitleaks"
  "aqua:koalaman/shellcheck shellcheck"
  "aqua:mvdan/sh shfmt"
  "aqua:helm/helm helm"
  "aqua:lycheeverse/lychee lychee"
  "aqua:bats-core/bats-core bats"
  "aqua:mikefarah/yq yq"
  "aqua:yannh/kubeconform kubeconform"
  "github:prometheus/prometheus promtool"
  "github:helm-unittest/helm-unittest helm-unittest" # a helm plugin: its folder is linked into helm-plugins/
)
TMP=""

die() {
  echo "tools: $*" >&2
  exit 1
}
usage() {
  echo "usage: tools.sh [--dry-run] install [TOOL...] | mise ARG..." >&2
  exit 2
}
cleanup() { rm -rf "${TMP:-}"; }
trap cleanup EXIT

dry_run=false
if [[ "${1:-}" == --dry-run ]]; then
  dry_run=true
  shift
fi
command="${1:-}"
[[ "${command}" == install || "${command}" == mise ]] || usage
shift

if [[ "${command}" == install && $# -gt 0 ]]; then
  rows=()
  for name in "$@"; do
    found=""
    for row in "${MISE_TOOLS[@]}"; do
      [[ "${row#* }" != "${name}" ]] || found="${row}"
    done
    [[ -n "${found}" ]] || {
      echo "tools: no tool ${name} in mise.toml" >&2
      exit 2
    }
    rows+=("${found}")
  done
  MISE_TOOLS=("${rows[@]}")
fi

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) platform=linux-amd64 ;;
  Darwin-arm64) platform=darwin-arm64 ;;
  *) die "unsupported platform $(uname -s)-$(uname -m)" ;;
esac

# The environment every mise run gets. No MISE_ variable of the caller and no token gets through.
for v in $(compgen -e | grep '^MISE_' || true); do unset "${v}"; done
export MISE_DATA_DIR="${TOOLS_DIR}/mise/data" MISE_CACHE_DIR="${TOOLS_DIR}/mise/cache" MISE_STATE_DIR="${TOOLS_DIR}/mise/state"
export MISE_CONFIG_DIR="${TOOLS_DIR}/mise/config" MISE_TMP_DIR="${TOOLS_DIR}/mise/tmp" MISE_SYSTEM_DATA_DIR="${TOOLS_DIR}/mise/system"
export MISE_SYSTEM_CONFIG_DIR="${TOOLS_DIR}/mise/system-config"
export MISE_GLOBAL_CONFIG_FILE="${TOOLS_DIR}/mise/no-global.toml" MISE_SYSTEM_CONFIG_FILE="${TOOLS_DIR}/mise/no-system.toml"
MISE_CEILING_PATHS="$(dirname "${REPO_ROOT}")"
export MISE_CEILING_PATHS MISE_OVERRIDE_CONFIG_FILENAMES=mise.toml
export MISE_TRUSTED_CONFIG_PATHS="${REPO_ROOT}" MISE_GITHUB_GH_CLI_TOKENS=false
unset GITHUB_TOKEN GITHUB_API_TOKEN GH_TOKEN MISE_GITHUB_TOKEN MISE_GITHUB_ENTERPRISE_TOKEN

pin() { # column of the mise row of this platform
  awk -F'\t' -v p="${platform}" -v c="$1" '!/^#/ && $1=="mise" && $3==p {print $c; exit}' "${PINS}"
}

install_mise() {
  local url sha got
  url="$(pin 4)"
  sha="$(pin 5)"
  [[ -n "${url}" && "${sha}" =~ ^[0-9a-f]{64}$ ]] || die "mise: no pin with a sha256 for ${platform} in ${PINS}"
  echo "==> mise $(pin 2)"
  [[ "${dry_run}" == false ]] || return 0
  TMP="$(mktemp -d)"
  # Eight tries over about two minutes: the file server of GitHub answers 503 for a minute at times.
  curl -fsSL --retry 7 --retry-connrefused --connect-timeout 15 --max-time 300 \
    --proto =https --proto-redir =https -o "${TMP}/mise" "${url}"
  got="$(if command -v sha256sum >/dev/null 2>&1; then sha256sum "${TMP}/mise"; else shasum -a 256 "${TMP}/mise"; fi)"
  [[ "${got%% *}" == "${sha}" ]] || die "mise: checksum mismatch: expected ${sha}, got ${got%% *}; refusing to install"
  mkdir -p "${TOOLS_DIR}/bin"
  chmod +x "${TMP}/mise"
  mv "${TMP}/mise" "${TOOLS_DIR}/bin/mise"
}

mise_run() { (cd "${REPO_ROOT}" && "${TOOLS_DIR}/bin/mise" "$@"); }

install_tools() {
  local row key exe bp found keys=()
  for row in "${MISE_TOOLS[@]}"; do
    keys+=("${row%% *}")
    echo "==> ${row#* } (${row%% *}: mise, locked)"
  done
  [[ "${dry_run}" == false ]] || return 0
  mise_run install --locked "${keys[@]}" || die "mise install failed; nothing was linked"
  for row in "${MISE_TOOLS[@]}"; do
    read -r key exe <<<"${row}"
    if [[ "${exe}" == helm-unittest ]]; then
      mkdir -p "${TOOLS_DIR}/helm-plugins"
      found="$(mise_run where "${key}")"
      ln -sfn "${found}" "${TOOLS_DIR}/helm-plugins/${exe}"
      continue
    fi
    found=""
    for bp in $(mise_run bin-paths "${key}"); do
      [[ -x "${bp}/${exe}" ]] && found="${bp}/${exe}" && break
    done
    [[ -n "${found}" ]] || die "'${exe}' not found in what mise installed"
    ln -sfn "${found}" "${TOOLS_DIR}/bin/${exe}"
  done
}

if [[ "${command}" == mise ]]; then
  [[ "${dry_run}" == true ]] || mise_run "$@"
  exit
fi
install_mise
install_tools
if [[ "${dry_run}" == true ]]; then echo "dry-run: nothing was installed"; else echo "done: tools in ${TOOLS_DIR}"; fi
