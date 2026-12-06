# Shot

A lightweight, native macOS menu bar screenshot tool focused exclusively on **Scroll Capture** and **instant copy-to-clipboard** — inspired by Macshot's scroll capture, without any extra bloat.

## Features

- **Menu bar only (`LSUIElement`)** — lives quietly in your macOS top bar with no Dock icon.
- **Scroll Capture (`⌘⇧X`)** — drag to select any scrollable region, scroll down (or horizontally), watch the live stitched preview beside the frame, and copy seamlessly.
  - Automatically handles sticky headers, sticky footers, overlay scrollbars, and accidental back-scrolling without duplicating content.
  - **Auto-Copy While Scrolling** (enabled by default): keeps your clipboard updated automatically whenever you pause scrolling, plus a **Copy** button in the floating HUD to copy immediately at any moment.
  - Press **`Return`** (or click **Done**) to finish and copy the stitched screenshot, **`Esc`** to cancel, or **Save** to export a PNG.
- **Quick Area Copy (`⌘⇧2`)** — drag to select any screen area and copy it straight to your clipboard with Retina DPI metadata. Hold `⌥` while releasing to switch into Scroll Capture.
- **No Accessibility permission needed** — only standard macOS **Screen Recording** permission is required.

## Build & Run

```bash
./scripts/build-app.sh
open build/Shot.app
```

To install permanently:

```bash
cp -R build/Shot.app /Applications/
open /Applications/Shot.app
```

## Run Stitcher Tests

```bash
swift run ShotCoreTests
```

## First-Time Permission

On first capture, macOS will ask for **Screen Recording** permission (`System Settings → Privacy & Security → Screen & System Audio Recording`). Enable **Shot** and trigger `⌘⇧X` or click the top bar icon.
