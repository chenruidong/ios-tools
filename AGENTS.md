# ios-tools Agent Guidelines

## Never leave duplicate versions of the same app on Apple devices

The user must **never** have two versions (or two different bundle IDs) of the same app installed side-by-side on an **iPhone**, **iPad**, **Apple Watch**, or **Mac**.

- Before installing or migrating an app (especially when changing bundle IDs such as `local.personal.<App>` → `com.chenruidong.<App>`, or switching between local Xcode deploys and TestFlight/App Store builds), always inspect installed apps on the target device first:
  ```bash
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  xcrun devicectl device info apps --device <DEVICE_UDID>
  ```
- If another bundle ID for the same app is already installed:
  1. **Check and preserve user data first** — copy/back up its `appDataContainer` (if accessible) and migrate any unsynced data into the target app/container before removing the old app.
  2. **Uninstall the old/duplicate bundle ID** so only a single copy exists on the device:
     ```bash
     xcrun devicectl device uninstall app --device <DEVICE_UDID> <OLD_BUNDLE_ID>
     ```
- `scripts/deploy.sh` enforces this automatically by refusing to install if a conflicting bundle ID for the same app is present on the target device. Pass `--replace-duplicates` only after verifying/migrating any user data (it also takes a best-effort local backup into `<tool>/build/backups/` before uninstalling).
- `scripts/deploy-mac.sh` likewise refuses to leave a second copy of the same `.app` in `/Applications` vs `~/Applications` unless `--replace-duplicates` is passed.
