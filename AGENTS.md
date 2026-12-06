# AGENTS.md

Guidance for coding agents working in this repository.

## Project Scope

**Shot** is a minimal, native macOS menu bar (`LSUIElement`) screenshot app built with Swift 6, AppKit, and ScreenCaptureKit.

- **Keep it focused**: Scroll Capture (stitch while scrolling + auto-copy/manual copy to clipboard, optional PNG save) and Quick Area Copy.
- **Non-goals**: Do not add annotation editors, screen/video recording, OCR, cloud uploads, beautify/backgrounds, or third-party dependencies unless explicitly requested.

## Architecture

- `Package.swift` — SwiftPM manifest targeting macOS 14+ (`swift-tools-version: 6.0`).
- `Sources/ShotCore/` — Pure, testable image-stitching library (`LumaBuffer`, `ScrollStitcher`). No AppKit/UI dependencies.
- `Sources/Shot/` — macOS menu bar executable:
  - `main.swift`, `AppDelegate.swift` — `NSStatusItem`, menu, preferences (`UserDefaults`), global hotkeys (`⌘⇧X` scroll capture, `⌘⇧2` quick area copy).
  - `Services/ScreenCaptureService.swift` — `ScreenCaptureKit` capture (`SCShareableContent`, `SCContentFilter`, `SCScreenshotManager`), coordinate conversion, permission checks.
  - `Services/ClipboardService.swift` — Retina-DPI PNG + TIFF clipboard writing, `NSSavePanel` export, shutter sound.
  - `Services/HotKeyManager.swift` — Carbon `RegisterEventHotKey` wrapper (works globally without Accessibility permission).
  - `Capture/ScrollCaptureSession.swift` — Async capture loop (~12 fps), background `StitchWorker` actor, debounced auto-copy while scrolling, temporary `Return`/`Escape` session hotkeys.
  - `UI/RegionSelectionController.swift` — Multi-monitor selection overlay windows with `.evenOdd` cutout and pixel dimension pill.
  - `UI/ScrollCaptureOverlay.swift` — Click-through (`ignoresMouseEvents = true`) frame drawn outside the captured rect.
  - `UI/ScrollCaptureHUD.swift` — Non-activating floating HUD (`Copy`, `Save`, `Done`, `Cancel`, live size/status).
  - `UI/ScrollCapturePreviewPanel.swift` — Non-activating live stitched strip preview beside the capture region.
  - `UI/ToastWindow.swift` — Brief bottom-right clipboard confirmation toast with thumbnail.
- `Tests/ShotCoreTests/ScrollStitcherTests.swift` — Standalone executable test runner for `ShotCore`.
- `Resources/Info.plist` — App bundle metadata (`LSUIElement = true`, `NSScreenCaptureUsageDescription`).
- `scripts/build-app.sh` — Builds release binary, generates `.icns`, packages `build/Shot.app`, and ad-hoc signs with bundle ID `com.local.shot.menubar`.

## Build, Test & Run

- **Run stitcher tests**:
  ```bash
  swift run ShotCoreTests
  ```
  *(Note: `ShotCoreTests` is an executable target rather than `XCTest`/`Testing` so tests run cleanly on machines with only Apple Command Line Tools installed, without requiring full Xcode.)*
- **Build & sign `.app` bundle**:
  ```bash
  ./scripts/build-app.sh
  ```
- **Verify bundle signature**:
  ```bash
  codesign --verify --deep --strict build/Shot.app
  ```
- **Launch**:
  ```bash
  open build/Shot.app
  ```

## Key Invariants & macOS Gotchas

1. **Coordinate systems**:
   - AppKit (`NSScreen`, `NSWindow`) uses bottom-left origin of the primary display (`frame.origin == .zero`), Y upward.
   - CoreGraphics & ScreenCaptureKit (`SCDisplay.frame`) use top-left origin of the primary display, Y downward.
   - `SCStreamConfiguration.sourceRect` is in **display-local points** relative to `scDisplay.frame`; `width`/`height` are in **pixels** (`points * backingScaleFactor`).
   - `CGImage.cropping(to:)` uses top-left origin; `CGContext.draw(_:in:)` uses bottom-left origin.
2. **Self-exclusion in ScreenCaptureKit**:
   - `ScreenCaptureService` excludes our own PID via `SCContentFilter(display:excludingApplications:exceptingWindows:)` and sets `showsCursor = false`. Keep all overlays/HUD/preview windows inside the same process so they never contaminate frames.
3. **Permissions**:
   - Only **Screen Recording** permission is required. Do not replace `HotKeyManager` (Carbon `RegisterEventHotKey`) with `NSEvent.addGlobalMonitorForEvents(matching: .keyDown)`, which requires Accessibility permission.
4. **Non-activating UI**:
   - `ScrollCaptureHUDPanel` and `ScrollCapturePreviewPanel` use `.nonactivatingPanel` and `canBecomeKey = false` so clicking HUD buttons never steals focus from the app being scrolled.
   - Avoid naming `@objc` methods on `NSWindow`/`NSPanel` subclasses `handleSave` / `handleClose` / `handlePrint`, which collide with `NSWindowScripting`.
5. **Swift 6 strict concurrency**:
   - Keep UI and AppKit types `@MainActor`. Run `ScrollStitcher` off the main thread inside `StitchWorker`.
6. **Generated artifacts**:
   - Never commit `.build/` or `build/`.
