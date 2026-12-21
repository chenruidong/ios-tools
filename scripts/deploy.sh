#!/bin/bash
# deploy.sh: build a tool in ios-tools, install it on an iPhone/iPad (USB, LAN, or Tailscale), and launch it.
#
#   scripts/deploy.sh notepad                 # Release build, install, launch
#   scripts/deploy.sh notepad --no-build      # install the last build
#   DEVICE=<uuid> scripts/deploy.sh notepad   # target a specific device
set -euo pipefail

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [ $# -lt 1 ] || [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
  echo "Usage: scripts/deploy.sh <tool-dir> [--no-build]"
  exit 2
fi

TOOL="${1%/}"
FLAG="${2:-}"
TOOL_DIR="$ROOT/$TOOL"
APP_ENV="$TOOL_DIR/app.env"

if [ ! -f "$APP_ENV" ]; then
  echo "Unknown tool '$TOOL' (missing $APP_ENV)"
  exit 1
fi

# Preserve any caller-supplied environment overrides before sourcing .env.local
CALLER_DEVICE="${DEVICE:-}"
CALLER_PREFIX="${BUNDLE_ID_PREFIX:-}"

if [ -f "$ROOT/.env.local" ]; then
  # shellcheck disable=SC1091
  source "$ROOT/.env.local"
fi

# shellcheck disable=SC1090
source "$APP_ENV"

if [ -n "$CALLER_DEVICE" ]; then
  DEVICE="$CALLER_DEVICE"
fi

if [ -n "$CALLER_PREFIX" ]; then
  BUNDLE_ID_PREFIX="$CALLER_PREFIX"
elif [ -z "${BUNDLE_ID_PREFIX:-}" ] && [ -f "$ROOT/local.xcconfig" ]; then
  if [ -n "${BUNDLE_ID_PREFIX_KEY:-}" ]; then
    BUNDLE_ID_PREFIX="$(awk -F= -v k="$BUNDLE_ID_PREFIX_KEY" '$0 ~ "^[[:space:]]*" k "[[:space:]]*=" {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$ROOT/local.xcconfig")"
  fi
  if [ -z "${BUNDLE_ID_PREFIX:-}" ]; then
    BUNDLE_ID_PREFIX="$(awk -F= '/^[[:space:]]*BUNDLE_ID_PREFIX[[:space:]]*=/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$ROOT/local.xcconfig")"
  fi
fi
BUNDLE_ID_PREFIX="${BUNDLE_ID_PREFIX:-com.example}"
BUNDLE="${BUNDLE_ID_PREFIX}.${BUNDLE_SUFFIX}"

APP="$TOOL_DIR/build/dd/Build/Products/Release-iphoneos/${SCHEME}.app"
LOG="$TOOL_DIR/build/deploy.log"
mkdir -p "$TOOL_DIR/build"

if [ "$FLAG" != "--no-build" ]; then
  echo "building ${SCHEME} (${BUNDLE})…"
  if ! xcodebuild -project "$TOOL_DIR/$PROJECT" -scheme "$SCHEME" -configuration Release \
       -destination 'generic/platform=iOS' -derivedDataPath "$TOOL_DIR/build/dd" \
       -allowProvisioningUpdates build > "$LOG" 2>&1; then
    grep -E "error:" "$LOG" | head -20
    echo "build failed (full log: $LOG)"
    exit 1
  fi
fi

if [ -z "${DEVICE:-}" ]; then
  DEVICE="$(xcrun devicectl list devices 2>/dev/null | grep -E " (available|connected)" | grep -Eo '[0-9A-F]{8}-([0-9A-F]{4}-){3}[0-9A-F]{12}' | head -n 1 || true)"
fi

if [ -z "${DEVICE:-}" ] || ! xcrun devicectl list devices 2>/dev/null | grep "$DEVICE" | grep -qE " (available|connected)"; then
  echo "Target device (${DEVICE:-none}) isn't available."
  echo "Connect your device via USB/LAN/Tailscale or set DEVICE=<CoreDevice UUID>."
  xcrun devicectl list devices 2>/dev/null || true
  exit 1
fi

install() {
  xcrun devicectl device install app --device "$DEVICE" "$APP" 2>&1 \
    | grep -E "installationURL|ERROR|error" | head -3
}

echo "installing ${SCHEME} to ${DEVICE}…"
out="$(install)"
if ! grep -q installationURL <<<"$out"; then
  # Over Tailscale the phone's dynamic tunnel port may have moved past the
  # relay's window; the relay catches the new port, so a retry connects.
  echo "$out"; echo "retrying…"; sleep 2
  out="$(install)"
  grep -q installationURL <<<"$out" || { echo "$out"; exit 1; }
fi
echo "installed"

if xcrun devicectl device process launch --device "$DEVICE" --terminate-existing "$BUNDLE" > /dev/null 2>&1; then
  echo "launched"
else
  echo "installed but not launched: unlock the device and open ${SCHEME} from the Home Screen"
fi
