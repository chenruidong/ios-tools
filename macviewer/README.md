# MacViewer

Minimal iOS & iPadOS remote Mac access app built in pure Swift (zero third-party dependencies). Connects to your Macs over **Tailscale** using macOS's built-in **Screen Sharing** (RFB 3.889 / Apple Diffie-Hellman), upgraded with **MacViewer Focus** for effortless one-handed iPhone use.

## Features

- **MacViewer Focus (iPhone-First Experience)**
  - **Thumb-Zone Focus Dock**: `Apps`, `Read`, `Tap Text`, `Type`, and `More` right at thumb reach — swipe horizontally on the dock to flip between your recent Mac windows.
  - **iOS-Style Apps & Mission Control**: Tap **Apps** to browse running Mac windows as native iOS cards (with real app icons, titles, search, 1-tap window framing, and 1-tap **Read**), plus instant macOS shortcuts (`⌃↑` Mission Control, `⌘Tab` Previous App, `⌘\`` Next Window, `⌘Space` Spotlight).
  - **Phone-Fitted Native Text Reader**: Tap **Read** (or arm **Tap Text** and tap any window on screen) to view that window's text fitted vertically to your iPhone screen — zero awkward zooming or horizontal dragging. Supports **Document** and **Code/Terminal** modes (with soft wrap, `A- / A+`, `Scroll ↓`, Copy, and inline Reply).
  - **Dual-Source Text Engine**: Reads exact live text in <150 ms via Accessibility when the optional Mac companion is running, and seamlessly falls back to off-main-thread **Apple Vision OCR** cropped to the tapped window on any Mac without it.
  - **Native iPhone Draft Composer**: Type, dictate, or use IME locally at 0 ms latency, then **Insert** or **Send ↵** cleanly — with 1-tap toggle to direct raw keyboard (`Esc`, `Tab`, `⌘`, `⌃`, `⌥`, arrows).
- **Native macOS Screen Sharing (RFB 3.8 / 3.889)**
  - **Apple Diffie-Hellman (Security Type 30)** — sign in with your regular macOS username and password without legacy VNC passwords.
  - Supports **ZRLE**, **CopyRect**, **Zlib**, **Raw**, and **DesktopSize** decoding over `Network.NWConnection`.
  - Properly maps macOS Screen Sharing modifiers (`Super_L` → `⌘`, `Meta_L` → `⌥`, `Control_L` → `⌃`).
- **Keychain Credential Storage**
  - Saved Mac profiles live locally; passwords are stored securely in iOS Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`) or prompted on connect.

## Setup on Your Mac & iPhone/iPad

1. On each Mac you want to access: open **System Settings → General → Sharing** and enable **Screen Sharing**.
2. Install and sign in to **Tailscale** on your Mac and iPhone/iPad.
3. Open **MacViewer**, tap **+**, and enter:
   - **Host**: your Mac's Tailscale MagicDNS FQDN (e.g. `macmini.tailxxxx.ts.net`) or Tailscale IP (`100.x.y.z`)
   - **Port**: `5900` (default)
   - **Username & Password**: your macOS account short name and password
4. *(Recommended — unlocks instant native iOS window cards, live Accessibility text reading, and fast Direct PTY Terminal over Tailscale HTTPS)*:
   ```bash
   brew install chenruidong/tap/macviewer-helper
   macviewer-helper
   ```
   Running `macviewer-helper` installs `MacViewerCompanion.app` + its LaunchAgent, publishes it privately on your tailnet (`tailscale serve`), automatically opens **System Settings → Privacy & Security → Accessibility** if permission isn't granted yet, waits until you flip the toggle, and prints the exact link to paste into MacViewer on iPhone.
   *(Or from a local checkout: `macviewer/Companion/bin/macviewer-helper`)*

## Project Layout

```text
macviewer/
├── Package.swift                 # SwiftPM package for testing RFBCore & FocusCore on macOS
├── MacViewer.xcodeproj           # Universal iOS + iPadOS Xcode project
├── Sources/RFBCore/              # Zero-dependency RFB protocol, ARD DH crypto, ZRLE, FocusModels
├── Tests/RFBCoreTests/           # RFB protocol, loopback ARD30, and FocusCore unit tests
├── App/                          # SwiftUI + UIKit iOS/iPadOS app
│   ├── Models/MacHost.swift
│   ├── Services/                 # KeychainStore, HostStore, CompanionClient, VisionTextReaderService, RemoteSessionController
│   └── Views/                    # HostListView, HostEditorView, RemoteSessionView, RemoteDesktopCanvasView, Focus/*
├── Companion/                    # Optional zero-dependency Swift Mac helper (NSWorkspace + AXUIElement + NWListener)
├── tools/make_project.py         # Regenerates MacViewer.xcodeproj deterministically
└── app.env                       # Shared ios-tools test/deploy config
```

## Build, Test & Deploy

Configure signing once in `../local.xcconfig` (see the root `README.md`), then run from the `ios-tools` repo root:

```bash
# Run core protocol + FocusCore unit tests (macOS SwiftPM)
swift test --package-path macviewer

# Regenerate MacViewer.xcodeproj after adding/removing Swift files
python3 macviewer/tools/make_project.py

# Build & test in Xcode (iOS Simulator)
scripts/test.sh macviewer

# Build & install to a connected iPhone or iPad (USB, LAN, or Tailscale)
scripts/deploy.sh macviewer
```
