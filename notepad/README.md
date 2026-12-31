# Notepad

A dead-simple iOS, iPadOS, and macOS scratchpad for quickly saving, pasting, copying, and syncing text across devices.

## Features

- **Instant scratchpad** — opens directly into a clean editor with automatic off-main-thread atomic saving (`Application Support/Notepad/notes.json`, migrating v1.0 `scratchpad.txt` automatically).
- **Local-first iCloud Sync (iPhone, iPad & Mac)** — syncs all notes across iPhone, iPad, and macOS privately via CloudKit (`CKSyncEngine`, iOS 17+ / macOS 14+) completely off the main thread (~0 ms added launch/typing latency), unifying existing notes from all devices automatically with non-destructive conflict preservation and silent APNs push updates.
- **Native macOS companion app** — shares the exact same `ScratchpadStore` and CloudKit `CKSyncEngine` sync engine with a fast native AppKit `NSTextView` editor, collapsible notes sidebar (`⌘⇧L`), one-click **Paste** (`⌘⇧V`), **Copy All** (`⌘⇧C`), **Share** (`.txt` via native macOS Share Picker) & **Save as `.txt`** (`⌘E`), **Clear** with Undo (`⌘⇧⌫`), **New Note** (`⌘N`), **Sync with iCloud** (`⌘R`), font-size shortcuts (`⌘+` / `⌘-` / `⌘0`), `notepad://new` URL support, and a non-intrusive iCloud sync status button.
- **One-tap Share as `.txt`** — tap Share to immediately share the note as a real `.txt` file via Apple's native share sheet (`UIActivityViewController` on iPhone & iPad for Save to Files, AirDrop, Messages, Mail, and third-party apps; `NSSharingServicePicker` + `File → Save as .txt…` `⌘E` on macOS) with an automatically sanitized filename derived from the note's first line.
- **One-tap Paste** — on iOS/iPadOS uses SwiftUI's native `PasteButton`, avoiding long-pressing and iOS's "Allow Paste" permission prompt. Inserts at the cursor when editing, or appends on a new line when unfocused.
- **Copy All** — copies the entire active note to the clipboard with feedback.
- **Clear (with Undo)** — clears the current note immediately in one tap/click, paired with a quick Undo button/toast to recover accidental clears.
- **Optional multi-note switcher (`New`)** — stays a single-note scratchpad by default with zero list UI. Tap/click **New** (or `⌘N`) to create additional notes; when more than one note exists:
  - **iPhone (compact width)**: a floating stack button appears above **Clear** — **hold & swipe up/down** to scrub through notes like the macOS Dock Downloads stack, or **tap** for the full list.
  - **iPad (regular width)**: a first-class **Notes** button sits in the bottom toolbar directly to the right of **Clear** and toggles a right-side notes sidebar beside the live editor (no full-screen overlay).
  - **macOS**: a collapsible left notes sidebar opens automatically when multiple notes exist (`⌘⇧L` to toggle), with right-click Copy All / Delete actions.
  - Titles are always derived from the first line of each note, with delete syncing across devices.
- **iPhone Action Button support** — press the hardware Action Button to jump straight into a fresh blank note with the keyboard ready:
  - **Direct Control (iOS 18+)**: **Settings → Action Button → Controls → Choose a Control → Notepad → New Note** (also available in Control Center and Lock Screen).
  - **Shortcut**: **Settings → Action Button → Shortcut → Notepad → New Note** (also works with Siri and the Shortcuts app).

## Install on macOS (Homebrew)

```bash
brew install --cask chenruidong/tap/notepad
```

## Build, Test, and Deploy

From the repository root (`ios-tools/`):

```bash
# Run iOS Simulator + macOS unit tests
scripts/test.sh notepad

# Build Release and install/launch on your iPhone or iPad
scripts/deploy.sh notepad

# Build Release macOS app (development signing) and install/launch /Applications/Notepad.app
scripts/deploy-mac.sh notepad

# Build universal Developer ID-signed, notarized DMG for direct distribution
SIGN_IDENTITY=<sha1> NOTARY_PROFILE=<profile> scripts/release-mac.sh notepad
```

To regenerate the Xcode project or icons after adding files:

```bash
cd notepad
swift tools/make_icon.swift App/Assets.xcassets/AppIcon.appiconset
python3 tools/make_project.py
```
