# Notepad

A dead-simple single-page iOS scratchpad for quickly saving, pasting, and copying text.

## Features

- **Instant scratchpad** — opens directly into a full-screen editor with automatic atomic saving (`Application Support/Notepad/scratchpad.txt`).
- **One-tap Paste** — uses SwiftUI's native `PasteButton`, avoiding long-pressing and iOS's "Allow Paste" permission prompt. Inserts at the cursor when editing, or appends on a new line when unfocused.
- **Copy All** — copies the entire scratchpad to the clipboard with haptic and visual feedback.
- **Clear (with Undo)** — clears immediately in one tap, paired with a quick Undo button/toast to recover accidental taps.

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
