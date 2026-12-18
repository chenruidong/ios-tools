# Dashboard

A lightweight, dependency-free iOS & iPadOS app for viewing `apps-dashboard` across multiple Macs with automatic failover and manual Mac switching.

## Features

- **Zero hardcoded addresses** — paste your Mac dashboard URLs manually in-app. They stay local on the device in `UserDefaults`.
- **Automatic failover (Default first)** — probes your Macs in priority order using `GET <base>/healthz` (with a one-time `HEAD <base>/` fallback on `404`), connects to the default Mac when online, and automatically falls over to the next responsive Mac when the default is offline.
- **Fallback banner & one-tap recovery** — when connected to a backup Mac, shows a subtle dismissible banner (`<Default> offline · Connected to <Backup>`) with a **Try Default** button.
- **Manual Mac switching** — switch to any saved Mac at any time from the top bar menu, or switch back to **Auto (Default first)**.
- **Runtime disconnect failover** — if the active Mac stops responding or returns a `5xx` error mid-session, Auto mode automatically fails over to the next responsive Mac; Manual mode offers **Retry** and **Fail Over to Next Mac**.
- **App card link handling** — handles `target="_blank"` and cross-origin app card links in an in-app `SFSafariViewController` sheet by default (with a **Done** button back to the dashboard), or in External Safari via Settings.
- **Easy URL management** — reorder failover priority via drag-and-drop, swipe to **Make Default** or delete, edit labels/URLs, bulk-paste multiple URLs (supports bare URLs, `Label: URL`, or Markdown links), and test all connections live with latency readout.

## Build, Test, and Deploy

From the repository root (`ios-tools/`):

```bash
# Run Simulator unit tests
scripts/test.sh dashboard

# Build Release and install/launch on your device
scripts/deploy.sh dashboard
```

To regenerate the Xcode project or icon after adding files:

```bash
cd dashboard
swift tools/make_icon.swift App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
python3 tools/make_project.py
```

## Launch Arguments (Visual Verification)

For UI verification via `devicectl` without touching saved URLs (all use an ephemeral in-memory store with synthetic example hosts):

- `-DemoEmpty` — first-launch onboarding view
- `-DemoConnected` — connected dashboard state
- `-DemoFallback` — connected to backup Mac with fallback banner
- `-DemoOffline` — all-offline screen with per-Mac failure reasons
- `-DemoSettings` — Manage URLs settings sheet
