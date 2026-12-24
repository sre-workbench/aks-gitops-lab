#!/usr/bin/env bash
# Run TFLint with the azurerm ruleset at pinned versions (ci/tflint-versions.env).
# Both downloads are checked against the pinned sha256 before anything runs.
# Used the same way in CI and on the laptop. Writes nothing into the repository.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=/dev/null
. ci/tflint-versions.env

if [ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]; then echo "FAIL lint.sh supports Linux x86_64 only"; exit 1; fi
if [ -z "${TFLINT_VERSION:-}" ] || [ -z "${TFLINT_SHA256:-}" ] || [ -z "${AZURERM_VERSION:-}" ] || [ -z "${AZURERM_SHA256:-}" ]; then
  echo "FAIL a version or sha256 is empty in ci/tflint-versions.env"; exit 1
fi

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

get() {  # get <url> <sha256> <file>: download, then refuse it unless the hash matches
  curl -fsSL --retry 3 -m 180 -o "$T/$3" "$1"
  if printf '%s  %s\n' "$2" "$T/$3" | sha256sum -c --quiet - >/dev/null 2>&1; then
    echo "PASS $3 matches the pinned sha256"
  else
    echo "FAIL $3 does not match the pinned sha256, nothing was run"; exit 1
  fi
}

get "https://github.com/terraform-linters/tflint/releases/download/$TFLINT_VERSION/tflint_linux_amd64.zip" "$TFLINT_SHA256" tflint.zip
get "https://github.com/terraform-linters/tflint-ruleset-azurerm/releases/download/$AZURERM_VERSION/tflint-ruleset-azurerm_linux_amd64.zip" "$AZURERM_SHA256" azurerm.zip
mkdir -p "$T/bin" "$T/plugins"
unzip -q -o "$T/tflint.zip" -d "$T/bin"
unzip -q -o "$T/azurerm.zip" -d "$T/plugins"

"$T/bin/tflint" --version
TFLINT_PLUGIN_DIR="$T/plugins" "$T/bin/tflint" --format compact
echo "PASS TFLint: main configuration, no issues"
TFLINT_PLUGIN_DIR="$T/plugins" "$T/bin/tflint" --chdir=bootstrap --config="$PWD/.tflint.hcl" --format compact
echo "PASS TFLint: bootstrap, no issues"
