#!/bin/bash
# A disposable AppKit host uses synthetic feeds and internal NSEvents. Does
# not register an extension, launch real clients or request AX permission.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != Darwin || ! -x /usr/bin/sandbox-exec ]]; then
  echo 'A macOS GUI session and sandbox-exec are required.' >&2
  exit 1
fi
work="$(/usr/bin/mktemp -d /private/tmp/monitor-native.XXXXXXXX)"
trap '/bin/rm -rf -- "$work"' EXIT
mkdir "$work"/{output,home,tmp,modules}
export HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work/tmp/"
export CODEX_HOME="$work/home/.codex" MONITOR_TEST_OUTPUT="$work/output"
export CLANG_MODULE_CACHE_PATH="$work/modules"
unset CODEX_BINARY_PATH SSH_AUTH_SOCK
compile=(-target "$(uname -m)-apple-macosx13.0" -swift-version 5 -parse-as-library
         -whole-module-optimization -module-cache-path "$work/modules" -I "$work")
for module in CodexUsageCore CodexUsageShared; do
  /usr/bin/swiftc "${compile[@]}" -module-name "$module" -emit-module \
    -emit-module-path "$work/$module.swiftmodule" -emit-object Sources/"$module"/*.swift -o "$work/$module.o"
done
appFiles=()
while IFS= read -r f; do appFiles+=("$f"); done < <(
  find Sources/CodexUsageBar -name '*.swift' ! -name 'CodexUsageBarApp.swift' ! -name 'MenuBarLabel.swift' | sort
)
/usr/bin/swiftc "${compile[@]}" -D MONITOR_NATIVE_TEST -o "$work/checks" \
  Tests/MonitorAppChecks.swift Sources/CodexUsageWidget/*.swift "${appFiles[@]}" \
  "$work/CodexUsageCore.o" "$work/CodexUsageShared.o"
cat > "$work/policy.sb" <<SB
(version 1)
(allow default)
(deny network*)
(deny file-read* (subpath "/Users"))
(deny file-write* (require-not (require-any (subpath "$work") (literal "/dev/null") (literal "/dev/tty"))))
(deny process-exec (require-not (literal "$work/checks")))
SB
(
  cd "$work"
  /usr/bin/sandbox-exec -f policy.sb "$work/checks"
)
if [[ -n "${MONITOR_TEST_PREVIEWS:-}" ]]; then
  mkdir -p "$MONITOR_TEST_PREVIEWS"
  cp "$work"/output/*.png "$MONITOR_TEST_PREVIEWS"
fi
