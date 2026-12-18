#!/bin/bash
# install.sh: Build MacViewerCompanion as a lightweight LSUIElement .app bundle,
# install a LaunchAgent on 127.0.0.1:<port>, and publish privately via Tailscale Serve.
#
#   Companion/scripts/install.sh                # uses port 8848
#   PORT=8848 Companion/scripts/install.sh
set -euo pipefail

PORT="${PORT:-8848}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
COMPANION_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
IOS_TOOLS_ROOT="$(cd "$COMPANION_DIR/../.." && pwd)"

BUNDLE_ID_PREFIX="com.example"
if [ -f "$IOS_TOOLS_ROOT/local.xcconfig" ]; then
  PREFIX_FROM_CFG="$(awk -F= '/^[[:space:]]*BUNDLE_ID_PREFIX[[:space:]]*=/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$IOS_TOOLS_ROOT/local.xcconfig")"
  if [ -n "$PREFIX_FROM_CFG" ]; then
    BUNDLE_ID_PREFIX="$PREFIX_FROM_CFG"
  fi
fi

BUNDLE_ID="${BUNDLE_ID_PREFIX}.MacViewerCompanion"
INSTALL_DIR="$HOME/Library/Application Support/MacViewerCompanion"
APP_BUNDLE="$INSTALL_DIR/MacViewerCompanion.app"
BIN_DEST="$APP_BUNDLE/Contents/MacOS/MacViewerCompanion"
PLIST_LABEL="local.macviewer-companion"
PLIST_PATH="$HOME/Library/LaunchAgents/${PLIST_LABEL}.plist"
LOG_PATH="$HOME/Library/Logs/macviewer-companion.log"

echo "Building MacViewerCompanion (release)…"
swift build --package-path "$COMPANION_DIR" -c release

BUILT_BIN="$COMPANION_DIR/.build/release/MacViewerCompanion"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
cp "$BUILT_BIN" "$BIN_DEST"
chmod +x "$BIN_DEST"

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>MacViewerCompanion</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleName</key><string>MacViewerCompanion</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF

# Prefer an Apple Development certificate when present in Keychain so macOS TCC Accessibility
# trust matches on Team + Bundle ID and survives rebuilds; fall back to ad-hoc signing otherwise.
SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/ {print $2; exit}' || true)"
if [ -n "$SIGN_IDENTITY" ]; then
  echo "Signing MacViewerCompanion.app with ${SIGN_IDENTITY}…"
  codesign --force --deep --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP_BUNDLE" >/dev/null 2>&1 || \
    codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP_BUNDLE" >/dev/null 2>&1 || true
else
  codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${PLIST_LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${BIN_DEST}</string>
    <string>--port</string>
    <string>${PORT}</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>5</integer>
  <key>StandardOutPath</key><string>${LOG_PATH}</string>
  <key>StandardErrorPath</key><string>${LOG_PATH}</string>
</dict>
</plist>
EOF

launchctl bootout "gui/$UID/${PLIST_LABEL}" 2>/dev/null || true
sleep 1
launchctl bootstrap "gui/$UID" "$PLIST_PATH"
sleep 1

echo "Checking loopback health on 127.0.0.1:${PORT}…"
curl -fsS "http://127.0.0.1:${PORT}/healthz" && echo ""

if command -v tailscale >/dev/null 2>&1; then
  echo "Publishing privately on tailnet port ${PORT}…"
  tailscale serve --bg --https="${PORT}" "http://127.0.0.1:${PORT}"
fi

echo "Done! App bundle: ${APP_BUNDLE}"
echo "To grant Accessibility (window titles, focus, live text), enable MacViewerCompanion.app in:"
echo "  System Settings -> Privacy & Security -> Accessibility"
