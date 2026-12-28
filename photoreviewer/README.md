# Photo Reviewer

A fast, zero-dependency iPhone & iPad app for reviewing random photos in your Apple Photo Library whenever you have a spare minute, and moving unwanted shots straight to **Recently Deleted**.

## Features

- **Instant cold launch & 3-tier background cache** — persists a pre-shuffled warm deck (`deck.json` + pre-rendered screen previews and grid thumbnails in `Caches/PhotoReviewerWarmDeck/`) alongside an in-memory `NSCache` and `PHCachingImageManager` sliding-window preheater, while lazily sampling indices over a chronological `PHFetchResult` (`O(batchSize)` even on 100k+ photo libraries).
- **Three intuitive tabs (Swipe, Gallery, Configure)** & **Library Filtering**:
  - **Swipe Mode** — single full-screen photo deck with the next random card pre-rendered underneath. Swipe **left** to delete, swipe **right** to keep (save = no library modification).
  - **Gallery Mode** — responsive multi-column random grid (pinch or tap `−`/`+` to adjust column density on iPhone & iPad). Select multiple photos directly (tap or drag across tiles) and tap **Delete**, or tap any photo to enter **Zoomed-In Mode** with a dedicated **Delete** button and `<1x` **pinch-in** (or pull-down) to collapse smoothly back to the grid.
  - **Quick Screenshot Filter & Configure Tab** — a quiet top-bar filter menu gives 2-tap switching between **All Photos**, **Screenshots Only**, and **All Except Screenshots** (plus any saved custom filters). Open the dedicated **Configure** tab to build any custom Include / Exclude combination across Apple Photos labels/tags (Screenshots, Favorites, Selfies, Live Photos, Portraits, Panoramas, HDR, Bursts, RAW, With Location) and your User & Shared Albums with Match Any / Match All rules and saved presets.
- **Adjustable batched Apple Photos deletion (default 10)** — iOS enforces a system-level PhotoKit confirmation whenever a third-party app moves photos to **Recently Deleted**. To keep swiping uninterrupted, single-photo delete decisions (Swipe Left and Zoomed-In Delete) queue instantaneously and flush together in **one single Apple Photos prompt every _N_ delete decisions** (default **10**; tap the top-bar **`0/10▾`** / **`/10▾`** badge anytime to pick `1`, `5`, `10`, `20`, `30`, `50`, `100`, or enter any custom number, tap **`🗑 N`** to flush early, or tap **`↶`** to undo the last swipe). Gallery multi-select **Delete (N)** flushes immediately in one prompt alongside any queued swipe deletes.
- **Native photo viewer & timeline context** — UIKit `UIScrollView` 1x–6x hardware pinch-zoom and double-tap zoom, HDR EDR display (`preferredImageDynamicRange = .high`), long-press `PHLivePhotoView` playback, cached reverse-geocoded place subtitles, swipe-up / `ⓘ` EXIF & Apple Maps location sheet, and **"Show in Library"** chronological neighbors (both an inline bottom filmstrip showing nearby burst shots within seconds/minutes and a full chronological Day/Moment timeline sheet).

## Build, Test, and Deploy

From the repository root (`ios-tools/`):

```bash
# Run Simulator unit tests
scripts/test.sh photoreviewer

# Build Release and install/launch on your iPhone or iPad
scripts/deploy.sh photoreviewer
```

To regenerate the app icon or Xcode project after adding source files:

```bash
cd photoreviewer
swift tools/make_icon.swift App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
python3 tools/make_project.py
```

## Launch Arguments (Visual Verification)

All demo flags use an ephemeral synthetic photo library (including a 4-frame espresso burst, scenic HDR shots, and a screenshot) without touching your personal Photo Library:

- `-DemoSwipe` — Swipe Mode with inline chronological burst filmstrip and location header
- `-DemoGallery` — Gallery Mode random grid
- `-DemoConfigure` — Dedicated Configure tab with default presets, photo labels/tags, and albums
- `-DemoScreenshotsOnly` — Swipe Mode filtered to **Screenshots Only**
- `-DemoExcludeScreenshots` — Gallery Mode filtered to **All Except Screenshots**
- `-DemoGallerySelect` — Gallery Mode with multi-select active and floating **Delete (3)** bar
- `-DemoZoom` — Gallery Zoomed-In viewer with dedicated **Delete** button and pinch-to-grid support
- `-DemoTimeline` — Full **"In Library"** chronological timeline sheet anchored on the current photo
- `-DemoInfo` — Photo Info inspector with camera EXIF and interactive Apple Map
- `-DemoPermission` — First-launch Photo Library permission onboarding screen
