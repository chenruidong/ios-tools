#!/bin/bash
# testflight.sh: archive an iOS tool in ios-tools and upload it to TestFlight
# using an App Store Connect API key (.p8).
#
#   scripts/testflight.sh jiaobei               # archive Release + upload to TestFlight
#   scripts/testflight.sh jiaobei --no-archive  # upload the last archive without rebuilding
#
# Credentials (gitignored, loaded in order):
#   1. ~/.appstoreconnect/config.env  (shared across all repos on this Mac)
#   2. .env.local                     (repo-local overrides)
#   3. Environment variables: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH
set -euo pipefail

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [ $# -lt 1 ] || [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
  echo "Usage: scripts/testflight.sh <tool-dir> [--no-archive]"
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

# Preserve caller-supplied overrides before sourcing config files
CALLER_KEY_ID="${ASC_KEY_ID:-}"
CALLER_ISSUER_ID="${ASC_ISSUER_ID:-}"
CALLER_KEY_PATH="${ASC_KEY_PATH:-}"
CALLER_TEAM="${DEVELOPMENT_TEAM:-}"
CALLER_PREFIX="${BUNDLE_ID_PREFIX:-}"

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

[ -n "$CALLER_KEY_ID" ] && ASC_KEY_ID="$CALLER_KEY_ID"
[ -n "$CALLER_ISSUER_ID" ] && ASC_ISSUER_ID="$CALLER_ISSUER_ID"
[ -n "$CALLER_KEY_PATH" ] && ASC_KEY_PATH="$CALLER_KEY_PATH"
[ -n "$CALLER_TEAM" ] && DEVELOPMENT_TEAM="$CALLER_TEAM"
[ -n "$CALLER_PREFIX" ] && BUNDLE_ID_PREFIX="$CALLER_PREFIX"

if [ -z "${DEVELOPMENT_TEAM:-}" ] && [ -f "$ROOT/local.xcconfig" ]; then
  DEVELOPMENT_TEAM="$(awk -F= '/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$ROOT/local.xcconfig")"
fi
if [ -z "${BUNDLE_ID_PREFIX:-}" ] && [ -f "$ROOT/local.xcconfig" ]; then
  if [ -n "${BUNDLE_ID_PREFIX_KEY:-}" ]; then
    BUNDLE_ID_PREFIX="$(awk -F= -v k="$BUNDLE_ID_PREFIX_KEY" '$0 ~ "^[[:space:]]*" k "[[:space:]]*=" {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$ROOT/local.xcconfig")"
  fi
  if [ -z "${BUNDLE_ID_PREFIX:-}" ]; then
    BUNDLE_ID_PREFIX="$(awk -F= '/^[[:space:]]*BUNDLE_ID_PREFIX[[:space:]]*=/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' "$ROOT/local.xcconfig")"
  fi
fi

if [ -z "${DEVELOPMENT_TEAM:-}" ]; then
  echo "Missing DEVELOPMENT_TEAM (set in local.xcconfig or environment)."
  exit 1
fi
if [ -z "${ASC_KEY_ID:-}" ] || [ -z "${ASC_ISSUER_ID:-}" ]; then
  echo "Missing ASC_KEY_ID or ASC_ISSUER_ID (set in ~/.appstoreconnect/config.env or .env.local)."
  exit 1
fi

ASC_KEY_PATH="${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8}"
if [ ! -f "$ASC_KEY_PATH" ]; then
  echo "Missing App Store Connect API key file: $ASC_KEY_PATH"
  exit 1
fi

BUNDLE_ID_PREFIX="${BUNDLE_ID_PREFIX:-com.example}"
BUNDLE="${BUNDLE_ID_PREFIX}.${BUNDLE_SUFFIX}"

# Pre-flight: ensure explicit Bundle ID is registered and check whether App Store Connect app record exists.
echo "checking App Store Connect for ${BUNDLE}…"
ASC_KEY_ID="$ASC_KEY_ID" ASC_ISSUER_ID="$ASC_ISSUER_ID" ASC_KEY_PATH="$ASC_KEY_PATH" \
BUNDLE="$BUNDLE" SCHEME="$SCHEME" python3 - <<'PY'
import base64, json, os, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

key_id = os.environ["ASC_KEY_ID"]
issuer_id = os.environ["ASC_ISSUER_ID"]
key_path = os.path.expanduser(os.environ["ASC_KEY_PATH"])
bundle = os.environ["BUNDLE"]
scheme = os.environ["SCHEME"]

def b64u(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")

def der_sig_to_raw(der: bytes) -> bytes:
    assert der[0] == 0x30
    idx = 2 if der[1] < 0x80 else 2 + (der[1] & 0x7f)
    assert der[idx] == 0x02
    r_len = der[idx + 1]
    r = der[idx + 2 : idx + 2 + r_len]
    idx = idx + 2 + r_len
    assert der[idx] == 0x02
    s_len = der[idx + 1]
    s = der[idx + 2 : idx + 2 + s_len]
    return r[-32:].rjust(32, b"\x00") + s[-32:].rjust(32, b"\x00")

now = int(time.time())
header = b64u(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"}, separators=(",", ":")).encode())
payload = b64u(json.dumps({"iss": issuer_id, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}, separators=(",", ":")).encode())
signing_input = f"{header}.{payload}".encode()
der_sig = subprocess.check_output(["openssl", "dgst", "-sha256", "-sign", key_path], input=signing_input)
jwt = f"{header}.{payload}.{b64u(der_sig_to_raw(der_sig))}"

def asc(method, path, body=None):
    url = f"https://api.appstoreconnect.apple.com{path}"
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": f"Bearer {jwt}",
        "Content-Type": "application/json",
    })
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            return resp.status, json.loads(resp.read().decode())
    except urllib.error.HTTPError as e:
        try:
            err = json.loads(e.read().decode())
        except Exception:
            err = {"raw": str(e)}
        return e.code, err

# 1. Ensure explicit Bundle ID exists
q_bundle = urllib.parse.quote(bundle, safe="")
code, bids = asc("GET", f"/v1/bundleIds?filter[identifier]={q_bundle}")
if code == 200:
    exact = [b for b in bids.get("data", []) if b["attributes"].get("identifier") == bundle]
    if not exact:
        c2, created = asc("POST", "/v1/bundleIds", {
            "data": {
                "type": "bundleIds",
                "attributes": {"identifier": bundle, "name": scheme, "platform": "IOS"},
            }
        })
        if c2 in (200, 201):
            print(f"registered explicit Bundle ID: {bundle}")
        else:
            print(f"warning: could not auto-register Bundle ID {bundle} (HTTP {c2})")

# 2. Check App Store Connect app record
code, apps = asc("GET", f"/v1/apps?filter[bundleId]={q_bundle}")
if code != 200:
    print(f"App Store Connect API error (HTTP {code}): {apps}", file=sys.stderr)
    sys.exit(1)
if not apps.get("data"):
    print(f"No App Store Connect app record found for '{bundle}'.", file=sys.stderr)
    print("Create it once at https://appstoreconnect.apple.com/apps (+ -> New App), then re-run:", file=sys.stderr)
    print(f"  scripts/testflight.sh {os.path.basename(os.environ.get('TOOL_DIR', '')) or scheme.lower()}", file=sys.stderr)
    sys.exit(3)
app = apps["data"][0]
print(f"found App Store Connect app: {app['attributes'].get('name')} ({bundle}, id {app['id']})")
PY

BUILD_DIR="$TOOL_DIR/build"
ARCHIVE="$BUILD_DIR/${SCHEME}.xcarchive"
EXPORT_DIR="$BUILD_DIR/testflight-export"
EXPORT_PLIST="$BUILD_DIR/TestFlightExportOptions.plist"
ARCHIVE_LOG="$BUILD_DIR/testflight-archive.log"
UPLOAD_LOG="$BUILD_DIR/testflight-upload.log"
mkdir -p "$BUILD_DIR"

if [ "$FLAG" != "--no-archive" ]; then
  echo "archiving ${SCHEME} (${BUNDLE})…"
  rm -rf "$ARCHIVE"
  if ! xcodebuild -project "$TOOL_DIR/$PROJECT" -scheme "$SCHEME" -configuration Release \
       -destination 'generic/platform=iOS' \
       -archivePath "$ARCHIVE" \
       -authenticationKeyPath "$ASC_KEY_PATH" \
       -authenticationKeyID "$ASC_KEY_ID" \
       -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
       -allowProvisioningUpdates archive > "$ARCHIVE_LOG" 2>&1; then
    grep -E "error:" "$ARCHIVE_LOG" | head -20
    echo "archive failed (full log: $ARCHIVE_LOG)"
    exit 1
  fi
fi

cat > "$EXPORT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>destination</key>
	<string>upload</string>
	<key>method</key>
	<string>app-store-connect</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>${DEVELOPMENT_TEAM}</string>
</dict>
</plist>
EOF

echo "uploading ${SCHEME} to TestFlight…"
rm -rf "$EXPORT_DIR"
if ! xcodebuild -exportArchive \
     -archivePath "$ARCHIVE" \
     -exportOptionsPlist "$EXPORT_PLIST" \
     -exportPath "$EXPORT_DIR" \
     -authenticationKeyPath "$ASC_KEY_PATH" \
     -authenticationKeyID "$ASC_KEY_ID" \
     -authenticationKeyIssuerID "$ASC_ISSUER_ID" \
     -allowProvisioningUpdates > "$UPLOAD_LOG" 2>&1; then
  grep -E "error:|ERROR" "$UPLOAD_LOG" | head -25
  echo "upload failed (full log: $UPLOAD_LOG)"
  exit 1
fi

echo "uploaded ${SCHEME} (${BUNDLE}) to TestFlight"
