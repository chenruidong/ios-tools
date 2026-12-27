#!/bin/bash
# deploy.sh: build a tool in ios-tools, install it on an iPhone/iPad (USB, LAN, or Tailscale), and launch it.
#
#   scripts/deploy.sh notepad                 # Release build, install, launch
#   scripts/deploy.sh notepad --no-build      # install the last build
#   DEVICE=<uuid> scripts/deploy.sh notepad   # target a specific device
#
# Optional App Store Connect API key auth for headless provisioning updates
# (loaded in order, same as scripts/testflight.sh):
#   1. ~/.appstoreconnect/config.env
#   2. .env.local
#   3. Environment variables: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH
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

# Preserve any caller-supplied environment overrides before sourcing config files
CALLER_DEVICE="${DEVICE:-}"
CALLER_PREFIX="${BUNDLE_ID_PREFIX:-}"
CALLER_KEY_ID="${ASC_KEY_ID:-}"
CALLER_ISSUER_ID="${ASC_ISSUER_ID:-}"
CALLER_KEY_PATH="${ASC_KEY_PATH:-}"

if [ -f "$HOME/.appstoreconnect/config.env" ]; then
  # shellcheck disable=SC1091
  source "$HOME/.appstoreconnect/config.env"
fi
if [ -f "$ROOT/.env.local" ]; then
  # shellcheck disable=SC1091
  source "$ROOT/.env.local"
fi

# shellcheck disable=SC1090
source "$APP_ENV"

[ -n "$CALLER_DEVICE" ] && DEVICE="$CALLER_DEVICE"
[ -n "$CALLER_PREFIX" ] && BUNDLE_ID_PREFIX="$CALLER_PREFIX"
[ -n "$CALLER_KEY_ID" ] && ASC_KEY_ID="$CALLER_KEY_ID"
[ -n "$CALLER_ISSUER_ID" ] && ASC_ISSUER_ID="$CALLER_ISSUER_ID"
[ -n "$CALLER_KEY_PATH" ] && ASC_KEY_PATH="$CALLER_KEY_PATH"

XCODEBUILD_AUTH_ARGS=()
if [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ]; then
  ASC_KEY_PATH="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8}"
  ASC_KEY_PATH="${ASC_KEY_PATH/#\~/$HOME}"
  if [ -f "$ASC_KEY_PATH" ]; then
    XCODEBUILD_AUTH_ARGS=(
      -authenticationKeyPath "$ASC_KEY_PATH"
      -authenticationKeyID "$ASC_KEY_ID"
      -authenticationKeyIssuerID "$ASC_ISSUER_ID"
    )
  else
    echo "warning: App Store Connect API key not found ($ASC_KEY_PATH); continuing without API key auth" >&2
  fi
fi

if [ -z "${BUNDLE_ID_PREFIX:-}" ] && [ -f "$ROOT/local.xcconfig" ]; then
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
       ${XCODEBUILD_AUTH_ARGS[@]+"${XCODEBUILD_AUTH_ARGS[@]}"} \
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
