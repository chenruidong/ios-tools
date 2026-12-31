#!/bin/bash
# deploy-mac.sh: build a macOS target in ios-tools, install it to /Applications, and launch it.
#
#   scripts/deploy-mac.sh notepad                      # Release build, install, launch
#   scripts/deploy-mac.sh notepad --no-build           # install the last build
#   scripts/deploy-mac.sh notepad --replace-duplicates # remove stray copy in other Applications dir
#   INSTALL_DIR=~/Applications scripts/deploy-mac.sh notepad
set -euo pipefail

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [ $# -lt 1 ] || [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
  echo "Usage: scripts/deploy-mac.sh <tool-dir> [--no-build] [--replace-duplicates]"
  exit 2
fi

TOOL="${1%/}"
shift
NO_BUILD=0
REPLACE_DUPLICATES=0
for arg in "$@"; do
  case "$arg" in
    --no-build) NO_BUILD=1 ;;
    --replace-duplicates) REPLACE_DUPLICATES=1 ;;
    -h|--help)
      echo "Usage: scripts/deploy-mac.sh <tool-dir> [--no-build] [--replace-duplicates]"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      echo "Usage: scripts/deploy-mac.sh <tool-dir> [--no-build] [--replace-duplicates]" >&2
      exit 2
      ;;
  esac
done
TOOL_DIR="$ROOT/$TOOL"
APP_ENV="$TOOL_DIR/app.env"

if [ ! -f "$APP_ENV" ]; then
  echo "Unknown tool '$TOOL' (missing $APP_ENV)"
  exit 1
fi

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

if [ -z "${MAC_SCHEME:-}" ]; then
  echo "Tool '$TOOL' does not define MAC_SCHEME in $APP_ENV"
  exit 1
fi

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

APP_NAME="${SCHEME}.app"
BUILT_APP="$TOOL_DIR/build/dd-mac/Build/Products/Release/${APP_NAME}"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
DEST_APP="${INSTALL_DIR}/${APP_NAME}"
LOG="$TOOL_DIR/build/deploy-mac.log"
mkdir -p "$TOOL_DIR/build"

if [ "$NO_BUILD" != "1" ]; then
  echo "building ${MAC_SCHEME} (${BUNDLE}) for macOS…"
  if ! xcodebuild -project "$TOOL_DIR/$PROJECT" -scheme "$MAC_SCHEME" -configuration Release \
       -destination 'platform=macOS' -derivedDataPath "$TOOL_DIR/build/dd-mac" \
       ${XCODEBUILD_AUTH_ARGS[@]+"${XCODEBUILD_AUTH_ARGS[@]}"} \
       -allowProvisioningUpdates build > "$LOG" 2>&1; then
    grep -E "error:" "$LOG" | head -20
    echo "build failed (full log: $LOG)"
    exit 1
  fi
fi

if [ ! -d "$BUILT_APP" ]; then
  echo "Built app not found at $BUILT_APP"
  exit 1
fi

# Prevent duplicate macOS copies across /Applications and ~/Applications.
ALT_DIR=""
if [ "$INSTALL_DIR" = "/Applications" ]; then
  ALT_DIR="$HOME/Applications"
elif [ "$INSTALL_DIR" = "$HOME/Applications" ]; then
  ALT_DIR="/Applications"
fi
if [ -n "$ALT_DIR" ] && [ -d "${ALT_DIR}/${APP_NAME}" ]; then
  if [ "$REPLACE_DUPLICATES" = "1" ]; then
    echo "removing stray duplicate ${ALT_DIR}/${APP_NAME}…"
    rm -rf "${ALT_DIR}/${APP_NAME}"
  else
    echo "ERROR: Duplicate app bundle exists at ${ALT_DIR}/${APP_NAME} (installing to ${DEST_APP})." >&2
    echo "Re-run with --replace-duplicates to remove the stray copy." >&2
    exit 1
  fi
fi

# Quit any running instance cleanly and wait for it to exit before replacing the bundle.
osascript -e "tell application id \"$BUNDLE\" to quit" >/dev/null 2>&1 || true
for _ in $(seq 1 25); do
  if ! pgrep -f "${DEST_APP}/Contents/MacOS/" >/dev/null 2>&1; then
    break
  fi
  sleep 0.2
done
if pgrep -f "${DEST_APP}/Contents/MacOS/" >/dev/null 2>&1; then
  pkill -f "${DEST_APP}/Contents/MacOS/" >/dev/null 2>&1 || true
  sleep 0.5
fi

echo "installing ${APP_NAME} to ${DEST_APP}…"
mkdir -p "$INSTALL_DIR"
rm -rf "$DEST_APP"
ditto "$BUILT_APP" "$DEST_APP"
echo "installed: $DEST_APP"

if [ "${NO_LAUNCH:-0}" != "1" ]; then
  open "$DEST_APP"
  echo "launched"
fi
