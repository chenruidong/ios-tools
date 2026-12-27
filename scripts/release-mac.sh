#!/bin/bash
# release-mac.sh: build a universal Developer ID-signed, notarized, stapled macOS DMG
# for an ios-tools app (for example Notepad).
#
# Required environment variables (kept out of git):
#   SIGN_IDENTITY   Developer ID Application certificate SHA-1 fingerprint
#   NOTARY_PROFILE  xcrun notarytool keychain profile name
#
# Optional environment variables:
#   PROVISION_PROFILE  Path to MAC_APP_DIRECT .provisionprofile (auto-discovered by bundle ID if omitted)
#   WORK_DIR           Isolated local release directory for receipts and artifacts
#   CHECK_SCRIPT       Optional verification script (e.g. ~/.agents/skills/macos-app/scripts/check.py)
#
# Example:
#   SIGN_IDENTITY=... NOTARY_PROFILE=... scripts/release-mac.sh notepad
set -euo pipefail
umask 077

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [ $# -lt 1 ] || [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
  echo "Usage: SIGN_IDENTITY=<sha1> NOTARY_PROFILE=<profile> scripts/release-mac.sh <tool-dir>"
  exit 2
fi

if [ -z "${SIGN_IDENTITY:-}" ] || [ -z "${NOTARY_PROFILE:-}" ]; then
  echo "SIGN_IDENTITY and NOTARY_PROFILE must be set." >&2
  exit 1
fi

TOOL="${1%/}"
TOOL_DIR="$ROOT/$TOOL"
APP_ENV="$TOOL_DIR/app.env"
if [ ! -f "$APP_ENV" ]; then
  echo "Unknown tool '$TOOL' (missing $APP_ENV)" >&2
  exit 1
fi

CALLER_PREFIX="${BUNDLE_ID_PREFIX:-}"
# shellcheck disable=SC1090
source "$APP_ENV"
if [ -z "${MAC_SCHEME:-}" ]; then
  echo "Tool '$TOOL' does not define MAC_SCHEME in $APP_ENV" >&2
  exit 1
fi

[ -n "$CALLER_PREFIX" ] && BUNDLE_ID_PREFIX="$CALLER_PREFIX"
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

CLOUDKIT_CONTAINER="${NOTEPAD_CLOUDKIT_CONTAINER:-}"
if [ -z "$CLOUDKIT_CONTAINER" ] && [ -f "$ROOT/local.xcconfig" ]; then
  CLOUDKIT_CONTAINER="$(awk -F= '/^[[:space:]]*NOTEPAD_CLOUDKIT_CONTAINER[[:space:]]*=/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$ROOT/local.xcconfig")"
fi
CLOUDKIT_CONTAINER="${CLOUDKIT_CONTAINER:-iCloud.${BUNDLE}}"

# Locate a matching Developer ID (MAC_APP_DIRECT) provisioning profile if not provided explicitly.
if [ -z "${PROVISION_PROFILE:-}" ]; then
  PROVISION_PROFILE="$(BUNDLE="$BUNDLE" python3 - <<'PY'
import os, pathlib, plistlib, subprocess, sys

bundle = os.environ["BUNDLE"]
dirs = [
    pathlib.Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles",
    pathlib.Path.home() / "Library/MobileDevice/Provisioning Profiles",
]
best = None
for d in dirs:
    if not d.exists():
        continue
    for p in d.glob("*.provisionprofile"):
        try:
            xml = subprocess.check_output(["security", "cms", "-D", "-i", str(p)], stderr=subprocess.DEVNULL)
            data = plistlib.loads(xml)
        except Exception:
            continue
        ent = data.get("Entitlements", {})
        app_id = ent.get("com.apple.application-identifier", "")
        if not app_id.endswith("." + bundle):
            continue
        # Developer ID (MAC_APP_DIRECT) profiles have no ProvisionedDevices and Production APS/CloudKit.
        if data.get("ProvisionedDevices"):
            continue
        if ent.get("com.apple.developer.icloud-container-environment") != "Production":
            continue
        created = data.get("CreationDate")
        if best is None or (created and created > best[0]):
            best = (created, str(p))
if best:
    print(best[1])
PY
)"
fi

if [ -z "${PROVISION_PROFILE:-}" ] || [ ! -f "$PROVISION_PROFILE" ]; then
  echo "No Developer ID (MAC_APP_DIRECT) provisioning profile found for ${BUNDLE}." >&2
  echo "Create/download one or pass PROVISION_PROFILE=/path/to/profile.provisionprofile." >&2
  exit 1
fi

WORK="${WORK_DIR:-$(mktemp -d -t "${TOOL}-release")}"
mkdir -p "$WORK"
echo "Release work dir: $WORK"
echo "Bundle ID:        $BUNDLE"
echo "CloudKit:         $CLOUDKIT_CONTAINER (Production)"
echo "Profile:          $PROVISION_PROFILE"

# 1. Build universal Release app cleanly (manual signing handled in step 2).
echo "1/6 Building universal Release ${MAC_SCHEME}…"
xcodebuild -project "$TOOL_DIR/$PROJECT" -scheme "$MAC_SCHEME" -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$WORK/dd" \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  build > "$WORK/build.log" 2>&1 || {
    grep -E "error:" "$WORK/build.log" | head -25
    echo "Build failed (full log: $WORK/build.log)" >&2
    exit 1
  }

BUILT_APP="$WORK/dd/Build/Products/Release/${SCHEME}.app"
APP="$WORK/stage/${SCHEME}.app"
mkdir -p "$WORK/stage"
rm -rf "$APP"
ditto "$BUILT_APP" "$APP"

VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist")"
ACTUAL_BUNDLE="$(plutil -extract CFBundleIdentifier raw -o - "$APP/Contents/Info.plist")"
if [ "$ACTUAL_BUNDLE" != "$BUNDLE" ]; then
  echo "Bundle ID mismatch: expected $BUNDLE, got $ACTUAL_BUNDLE" >&2
  exit 1
fi

# 2. Embed Developer ID provisioning profile & sign with hardened runtime + release entitlements.
echo "2/6 Embedding profile and signing ${SCHEME}.app (${VERSION})…"
cp "$PROVISION_PROFILE" "$APP/Contents/embedded.provisionprofile"

ENT_TEMPLATE="$TOOL_DIR/MacApp/NotepadMacRelease.entitlements"
ENT_OUT="$WORK/release.entitlements"
PROVISION_PROFILE="$PROVISION_PROFILE" ENT_TEMPLATE="$ENT_TEMPLATE" ENT_OUT="$ENT_OUT" \
BUNDLE="$BUNDLE" CLOUDKIT_CONTAINER="$CLOUDKIT_CONTAINER" python3 - <<'PY'
import os, pathlib, plistlib, subprocess, sys

profile_path = os.environ["PROVISION_PROFILE"]
template_path = os.environ["ENT_TEMPLATE"]
out_path = os.environ["ENT_OUT"]
bundle = os.environ["BUNDLE"]
container = os.environ["CLOUDKIT_CONTAINER"]

profile_xml = subprocess.check_output(["security", "cms", "-D", "-i", profile_path], stderr=subprocess.DEVNULL)
profile = plistlib.loads(profile_xml)
prof_ent = profile.get("Entitlements", {})
app_id = prof_ent.get("com.apple.application-identifier")
team_id = prof_ent.get("com.apple.developer.team-identifier")

if not app_id or not team_id:
    sys.exit("Provisioning profile is missing com.apple.application-identifier or com.apple.developer.team-identifier")
if app_id != f"{team_id}.{bundle}":
    sys.exit(f"Provisioning profile application-identifier mismatch: expected {team_id}.{bundle}, got {app_id}")

raw_template = pathlib.Path(template_path).read_text().replace("$(NOTEPAD_CLOUDKIT_CONTAINER)", container)
ent = plistlib.loads(raw_template.encode("utf-8"))
ent["com.apple.application-identifier"] = app_id
ent["com.apple.developer.team-identifier"] = team_id

with open(out_path, "wb") as f:
    plistlib.dump(ent, f, fmt=plistlib.FMT_XML, sort_keys=True)
PY

codesign --force --options runtime --timestamp \
  --entitlements "$ENT_OUT" \
  --sign "$SIGN_IDENTITY" \
  "$APP"

codesign --verify --deep --strict --verbose=2 "$APP"
codesign --display --verbose=4 "$APP" > "$WORK/app-codesign.txt" 2>&1
codesign --display --entitlements - --xml "$APP" > "$WORK/app-entitlements.xml" 2>/dev/null

# Verify CloudKit-critical entitlements (including application-identifier & team-identifier) are sealed in the signature.
ENT_SIGNED="$WORK/app-entitlements.xml" ENT_EXPECTED="$ENT_OUT" CLOUDKIT_CONTAINER="$CLOUDKIT_CONTAINER" python3 - <<'PY'
import os, pathlib, plistlib, sys

signed = plistlib.loads(pathlib.Path(os.environ["ENT_SIGNED"]).read_bytes())
expected = plistlib.loads(pathlib.Path(os.environ["ENT_EXPECTED"]).read_bytes())
container = os.environ["CLOUDKIT_CONTAINER"]

for key in (
    "com.apple.application-identifier",
    "com.apple.developer.team-identifier",
    "com.apple.developer.aps-environment",
    "com.apple.developer.icloud-container-environment",
):
    if signed.get(key) != expected.get(key):
        sys.exit(f"Signed entitlement mismatch for {key}: expected {expected.get(key)!r}, got {signed.get(key)!r}")

if container not in (signed.get("com.apple.developer.icloud-container-identifiers") or []):
    sys.exit(f"Signed entitlements missing CloudKit container {container!r}")
if "CloudKit" not in (signed.get("com.apple.developer.icloud-services") or []):
    sys.exit("Signed entitlements missing CloudKit service")
print("  verified signed entitlements:", signed["com.apple.application-identifier"], "env=", signed["com.apple.developer.icloud-container-environment"])
PY

notarize_and_verify() {
  local input="$1"
  local prefix="$2"
  test ! -e "${prefix}-submit.json" || { echo "Refusing to reuse submission prefix $prefix" >&2; exit 1; }
  shasum -a 256 "$input" > "${prefix}-upload.sha256"
  xcrun notarytool submit "$input" --keychain-profile "$NOTARY_PROFILE" \
    --no-wait --output-format json > "${prefix}-submit.json"
  local id
  id="$(plutil -extract id raw -o - "${prefix}-submit.json")"
  echo "  submitted $(basename "$input") -> id=${id}"
  xcrun notarytool wait "$id" --keychain-profile "$NOTARY_PROFILE" > "${prefix}-wait.txt"
  xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" "${prefix}-log.json"
  test "$(plutil -extract jobId raw -o - "${prefix}-log.json")" = "$id"
  test "$(plutil -extract status raw -o - "${prefix}-log.json")" = "Accepted"
  test "$(plutil -extract sha256 raw -o - "${prefix}-log.json")" = "$(cut -c 1-64 "${prefix}-upload.sha256")"
  echo "  notarization Accepted (id=${id})"
}

# 3. Notarize and staple the .app bundle.
echo "3/6 Notarizing ${SCHEME}.app…"
APP_ZIP="$WORK/${SCHEME}-app.zip"
ditto -c -k --keepParent "$APP" "$APP_ZIP"
notarize_and_verify "$APP_ZIP" "$WORK/app"
xcrun stapler staple "$APP"

if [ -n "${CHECK_SCRIPT:-}" ] && [ -f "$CHECK_SCRIPT" ]; then
  python3 -I -B "$CHECK_SCRIPT" verify "$APP"
fi

# 4. Create, sign, notarize, and staple the DMG.
echo "4/6 Packaging and signing ${SCHEME}-${VERSION}.dmg…"
PAYLOAD="$WORK/payload"
mkdir -p "$PAYLOAD"
ditto "$APP" "$PAYLOAD/${SCHEME}.app"
ln -s /Applications "$PAYLOAD/Applications"

DMG="$WORK/${SCHEME}-${VERSION}.dmg"
hdiutil create -volname "$SCHEME" -srcfolder "$PAYLOAD" -format UDZO "$DMG" > "$WORK/hdiutil.log" 2>&1
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
codesign --verify --strict --verbose=2 "$DMG"

echo "5/6 Notarizing ${SCHEME}-${VERSION}.dmg…"
notarize_and_verify "$DMG" "$WORK/dmg"
xcrun stapler staple "$DMG"

# 6. Final verification of DMG and mounted inner app.
echo "6/6 Verifying stapled DMG and mounted app…"
if [ -n "${CHECK_SCRIPT:-}" ] && [ -f "$CHECK_SCRIPT" ]; then
  python3 -I -B "$CHECK_SCRIPT" verify "$DMG"
fi
(
  MOUNT="$(mktemp -d)"
  hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT" "$DMG" > /dev/null
  trap 'hdiutil detach "$MOUNT" > /dev/null 2>&1 || true; rmdir "$MOUNT" 2>/dev/null || true' EXIT
  INNER="$MOUNT/${SCHEME}.app"
  if [ -n "${CHECK_SCRIPT:-}" ] && [ -f "$CHECK_SCRIPT" ]; then
    python3 -I -B "$CHECK_SCRIPT" verify "$INNER"
  else
    codesign --verify --deep --strict --verbose=2 "$INNER"
    xcrun stapler validate "$INNER"
  fi
  PLIST="$INNER/Contents/Info.plist"
  echo "  Bundle ID: $(plutil -extract CFBundleIdentifier raw -o - "$PLIST")"
  echo "  Version:   $(plutil -extract CFBundleShortVersionString raw -o - "$PLIST")"
  echo "  Archs:     $(lipo -archs "$INNER/Contents/MacOS/$(plutil -extract CFBundleExecutable raw -o - "$PLIST")")"
)

SHA256="$(shasum -a 256 "$DMG" | awk '{print $1}')"
echo "$SHA256  $(basename "$DMG")" > "$WORK/dmg-final.sha256"
echo "DMG_PATH=$DMG"
echo "DMG_SHA256=$SHA256"
echo "VERSION=$VERSION"
