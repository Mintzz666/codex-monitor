#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/Scripts/version.sh"

cd "$ROOT"

swift build
BIN_DIR="$(swift build --show-bin-path)"

staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
for language in zh-Hans en; do
  output="$staging/usage-popover.png"
  if [[ "$language" == en ]]; then
    output="$staging/usage-popover-en.png"
  fi
  CODEX_USAGE_BAR_DOCUMENTATION_VERSION="$VERSION" \
    CODEX_USAGE_BAR_DOCUMENTATION_LANGUAGE="$language" \
    CODEX_USAGE_BAR_DOCUMENTATION_RADAR_LIVE=0 \
    CODEX_USAGE_BAR_DOCUMENTATION_SNAPSHOT="$output" \
    "$BIN_DIR/CodexUsageBar"
  test -s "$output"
  file "$output"
done
mv "$staging/usage-popover.png" "$staging/usage-popover-en.png" "$ROOT/docs/images/"
