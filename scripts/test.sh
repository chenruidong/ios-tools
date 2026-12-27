#!/bin/bash
# test.sh: run XCTest suites on an available iPhone Simulator for one or all tools.
#
#   scripts/test.sh           # test every tool containing app.env
#   scripts/test.sh notepad   # test a single tool
set -euo pipefail

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

SIM_ID="${SIM_ID:-$(xcrun simctl list devices available | grep -E "iPhone " | grep -Eo '[0-9A-F]{8}-([0-9A-F]{4}-){3}[0-9A-F]{12}' | head -n 1 || true)}"
if [ -z "$SIM_ID" ]; then
  echo "No available iPhone Simulator found."
  exit 1
fi

tools=()
if [ $# -gt 0 ]; then
  for arg in "$@"; do
    tools+=("${arg%/}")
  done
else
  for envfile in "$ROOT"/*/app.env; do
    [ -f "$envfile" ] || continue
    tools+=("$(basename "$(dirname "$envfile")")")
  done
fi

if [ "${#tools[@]}" -eq 0 ]; then
  echo "No tools found."
  exit 1
fi

for tool in "${tools[@]}"; do
  tool_dir="$ROOT/$tool"
  app_env="$tool_dir/app.env"
  if [ ! -f "$app_env" ]; then
    echo "Unknown tool '$tool' (missing $app_env)"
    exit 1
  fi
  MAC_SCHEME=""
  # shellcheck disable=SC1090
  source "$app_env"
  mkdir -p "$tool_dir/build"
  log="$tool_dir/build/test.log"
  echo "testing ${SCHEME} on Simulator ${SIM_ID}…"
  if ! xcodebuild -project "$tool_dir/$PROJECT" -scheme "$SCHEME" \
       -destination "platform=iOS Simulator,id=$SIM_ID" \
       -derivedDataPath "$tool_dir/build/dd-sim" \
       CODE_SIGNING_ALLOWED=NO test > "$log" 2>&1; then
    grep -E "error:|failed|Test Case" "$log" | tail -30
    echo "tests failed for ${tool} (full log: $log)"
    exit 1
  fi
  grep -E "Executed" "$log" | tail -1

  if [ -n "$MAC_SCHEME" ]; then
    mac_log="$tool_dir/build/test-mac.log"
    echo "testing ${MAC_SCHEME} on macOS…"
    if ! xcodebuild -project "$tool_dir/$PROJECT" -scheme "$MAC_SCHEME" \
         -destination "platform=macOS" \
         -derivedDataPath "$tool_dir/build/dd-mac-test" \
         CODE_SIGN_IDENTITY="-" CODE_SIGN_ENTITLEMENTS="" CODE_SIGNING_REQUIRED=NO test > "$mac_log" 2>&1; then
      grep -E "error:|failed|Test Case" "$mac_log" | tail -30
      echo "macOS tests failed for ${tool} (full log: $mac_log)"
      exit 1
    fi
    grep -E "Executed" "$mac_log" | tail -1
  fi
done
