# ios-tools

A collection of small, single-purpose iOS apps I build for personal use. Each top-level directory is a self-contained Xcode app with zero third-party dependencies.

## Tools

| Directory | App | Description |
| --- | --- | --- |
| [`dashboard/`](dashboard/) | **Dashboard** | Lightweight `apps-dashboard` iPhone & iPad viewer with user-pasted Mac URLs (no hardcoded tailnet addresses), automatic default-first `/healthz` failover, manual Mac switching, pull-to-refresh, and `SFSafariViewController` / external Safari handling for app card links. |
| [`jiaobei/`](jiaobei/) | **Jiaobei** | Pure-Swift iPhone & iPad Jiaobei (擲筊) moon-block divination app with automatic CoreMotion shake-to-toss, manual toss button, bundled bamboo shake and wood landing audio, and zero third-party dependencies. |
| [`macviewer/`](macviewer/) | **MacViewer** | Pure-Swift iPhone & iPad remote Mac client over Tailscale using built-in macOS Screen Sharing (RFB 3.889 / Apple Diffie-Hellman) with zero third-party dependencies. |
| [`notepad/`](notepad/) | **Notepad** | Dead-simple auto-saving iPhone, iPad & macOS scratchpad with local-first CloudKit iCloud sync, one-tap **Paste**, **Copy All**, **Share `.txt`** via Apple's native share sheet, **Clear** with Undo, an adaptive multi-note switcher (floating stack on iPhone, right-side panel on iPad, collapsible sidebar on macOS), and iPhone **Action Button** support (`New Note`). |
| [`photoreviewer/`](photoreviewer/) | **Photo Reviewer** | Instant-launching iPhone & iPad random photo reviewer with 3-tier background warm caching, Swipe mode (swipe left to delete, swipe right to keep), Gallery mode (multi-select batch delete or tap-to-zoom with dedicated Delete button and pinch-back-to-grid), native HDR/Live Photo zoom, location/EXIF map inspector, chronological **"In Library"** timeline context, and direct deletion to Apple Photos' Recently Deleted. |

## Quick Start

### 1. Configure signing (once for the whole repo)

```bash
cp local.xcconfig.example local.xcconfig
```

Edit `local.xcconfig` (gitignored) with your Apple Developer Team ID and bundle identifier prefix:

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
BUNDLE_ID_PREFIX = local.personal
```

Optionally copy `.env.local.example` to `.env.local` if you want to pin a specific CoreDevice UUID for CLI deploys (otherwise `scripts/deploy.sh` auto-selects the first available/connected device).

### 2. Run in Xcode or deploy from the CLI

- **Xcode**: Open `<tool>/<App>.xcodeproj` (for example `notepad/Notepad.xcodeproj`), select your device or Simulator, and press **Run**.
- **CLI tests (iOS Simulator)**:
  ```bash
  scripts/test.sh           # run tests for all tools
  scripts/test.sh notepad   # run tests for one tool
  ```
- **CLI deploy (USB, LAN, or Tailscale)**:
  ```bash
  scripts/deploy.sh notepad
  scripts/deploy.sh notepad --no-build
  scripts/deploy.sh notepad --replace-duplicates
  DEVICE=<coredevice-uuid> scripts/deploy.sh notepad
  ```
  `scripts/deploy.sh` checks the target device first and refuses to leave two bundle IDs of the same app installed side-by-side (use `--replace-duplicates` after migrating any user data).
- **Install macOS Notepad via Homebrew**:
  ```bash
  brew install --cask chenruidong/tap/notepad
  ```
- **CLI deploy (macOS app to `/Applications`)**:
  ```bash
  scripts/deploy-mac.sh notepad
  ```
- **CLI TestFlight upload** (using an App Store Connect API key in `~/.appstoreconnect/config.env`):
  ```bash
  scripts/testflight.sh jiaobei
  scripts/testflight.sh jiaobei --no-archive
  ```

## Adding a New Tool

1. Create `<tool>/` with `App/`, `Tests/`, `app.env`, `README.md`, and `tools/make_project.py`.
2. Point the Xcode project's build configurations at `../Config.xcconfig` and set `PRODUCT_BUNDLE_IDENTIFIER = "$(BUNDLE_ID_PREFIX).<AppName>"`.
3. Add a 3-line `<tool>/app.env`:
   ```bash
   PROJECT="MyTool.xcodeproj"
   SCHEME="MyTool"
   BUNDLE_SUFFIX="MyTool"
   ```
4. Add a row to the table above. `scripts/test.sh <tool>` and `scripts/deploy.sh <tool>` work automatically.

## Versioning & Release Tags

Each tool versions independently using app-prefixed tags: `<tool>-v<X.Y.Z>` (for example `notepad-v1.3.1`, `macviewer-v1.5.0`, `dashboard-v1.0.0`). Older unprefixed `v1.0.0`–`v1.4.2` tags are kept for backwards compatibility; use `<tool>-v<X.Y.Z>` for all new releases.

## License

MIT — see [LICENSE](LICENSE).
