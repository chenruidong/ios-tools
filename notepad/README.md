# Notepad

A dead-simple single-page iOS scratchpad for quickly saving, pasting, and copying text.

## Features

- **Instant scratchpad** — opens directly into a full-screen editor with automatic off-main-thread atomic saving (`Application Support/Notepad/notes.json`, migrating v1.0 `scratchpad.txt` automatically).
- **Local-first iCloud Sync** — syncs all notes across iPhone and iPad privately via CloudKit (`CKSyncEngine`, iOS 17+) completely off the main thread (~0 ms added launch/typing latency), unifying existing notes from both devices automatically with non-destructive conflict preservation.
- **One-tap Paste** — uses SwiftUI's native `PasteButton`, avoiding long-pressing and iOS's "Allow Paste" permission prompt. Inserts at the cursor when editing, or appends on a new line when unfocused.
- **Copy All** — copies the entire active note to the clipboard with haptic and visual feedback.
- **Clear (with Undo)** — clears the current note immediately in one tap, paired with a quick Undo button/toast to recover accidental taps.
- **Optional multi-note switcher (`New`)** — stays a single-note scratchpad by default with zero list UI. Tap **New** (or `⌘N`) to create additional notes; when more than one note exists:
  - **iPhone (compact width)**: a floating stack button appears above **Clear** — **hold & swipe up/down** to scrub through notes like the macOS Dock Downloads stack, or **tap** for the full list.
  - **iPad (regular width)**: a first-class **Notes** button sits in the bottom toolbar directly to the right of **Clear** and toggles a right-side notes sidebar beside the live editor (no full-screen overlay).
  - Titles are always derived from the first line of each note, with swipe-to-delete in the list.
- **iPhone Action Button support** — press the hardware Action Button to jump straight into a fresh blank note with the keyboard ready:
  - **Direct Control (iOS 18+)**: **Settings → Action Button → Controls → Choose a Control → Notepad → New Note** (also available in Control Center and Lock Screen).
  - **Shortcut**: **Settings → Action Button → Shortcut → Notepad → New Note** (also works with Siri and the Shortcuts app).

## Build, Test, and Deploy

From the repository root (`ios-tools/`):

```bash
# Run Simulator unit tests
scripts/test.sh notepad

# Build Release and install/launch on your device
scripts/deploy.sh notepad
```

To regenerate the Xcode project or icon after adding files:

```bash
cd notepad
swift tools/make_icon.swift App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
python3 tools/make_project.py
```
