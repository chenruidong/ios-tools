# Notepad

A dead-simple single-page iOS scratchpad for quickly saving, pasting, and copying text.

## Features

- **Instant scratchpad** — opens directly into a full-screen editor with automatic atomic saving (`Application Support/Notepad/notes.json`, migrating v1.0 `scratchpad.txt` automatically).
- **One-tap Paste** — uses SwiftUI's native `PasteButton`, avoiding long-pressing and iOS's "Allow Paste" permission prompt. Inserts at the cursor when editing, or appends on a new line when unfocused.
- **Copy All** — copies the entire active note to the clipboard with haptic and visual feedback.
- **Clear (with Undo)** — clears the current note immediately in one tap, paired with a quick Undo button/toast to recover accidental taps.
- **Optional multi-note stack (`New`)** — stays a single-note scratchpad by default with zero list UI. Tap **New** to create additional notes; when more than one note exists, a floating stack button appears above **Clear**:
  - **Hold & swipe up/down** to scrub through notes like the macOS Dock Downloads stack and switch on release.
  - **Tap** to open the full list of notes (titled by the first line of each note, with swipe-to-delete); tap any note to jump straight back to it.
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
