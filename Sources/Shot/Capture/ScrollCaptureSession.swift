import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import ShotCore

/// Background actor owning `ScrollStitcher` so frame analysis and bitmap compositing
/// never block the UI thread while scrolling.
private actor StitchWorker {
    private let stitcher = ScrollStitcher()

    struct Snapshot: Sendable {
        let strips: [CGImage]
        let axis: ScrollAxis
        let totalWidth: Int
        let totalHeight: Int
        let frameCount: Int
    }

    func processFrame(_ image: CGImage) -> (update: StitchUpdate, snapshot: Snapshot) {
        let update = stitcher.processFrame(image)
        let snapshot = Snapshot(
            strips: stitcher.displayStrips,
            axis: stitcher.axis,
            totalWidth: stitcher.totalWidth,
            totalHeight: stitcher.totalHeight,
            frameCount: stitcher.frameCount
        )
        return (update, snapshot)
    }

    func renderFinalImage() -> CGImage? {
        stitcher.renderFinalImage()
    }
}

/// Manages an active live scrolling screenshot session.
@MainActor
final class ScrollCaptureSession {
    struct Preferences {
        var autoCopyWhileScrolling: Bool
        var playSound: Bool
    }

    var onSessionEnded: (() -> Void)?

    private let appKitRect: CGRect
    private let preferences: Preferences
    private let worker = StitchWorker()

    private var preparedRegion: PreparedCaptureRegion?
    private var overlayWindow: ScrollCaptureOverlayWindow?
    private var hudPanel: ScrollCaptureHUDPanel?
    private var previewPanel: ScrollCapturePreviewPanel?

    private var captureLoopTask: Task<Void, Never>?
    private var autoCopyDebounceTask: Task<Void, Never>?
    private var borderFlashTask: Task<Void, Never>?

    private var doneHotKeyID: UInt32?
    private var escapeHotKeyID: UInt32?

    private var isRunning = false
    private var latestScaleFactor: CGFloat = 2.0
    private var latestDimensions: (width: Int, height: Int) = (0, 0)

    init(appKitRect: CGRect, preferences: Preferences) {
        self.appKitRect = appKitRect
        self.preferences = preferences
    }

    func start() async throws {
        let prepared = try await ScreenCaptureService.shared.prepareRegion(appKitRect: appKitRect)
        self.preparedRegion = prepared
        self.latestScaleFactor = prepared.scaleFactor
        self.isRunning = true

        // Build UI overlays (all excluded from ScreenCaptureKit automatically via PID exclusion).
        let overlay = ScrollCaptureOverlayWindow(captureRect: prepared.appKitRect)
        let hud = ScrollCaptureHUDPanel(anchorRect: prepared.appKitRect)
        let preview = ScrollCapturePreviewPanel(anchorRect: prepared.appKitRect)

        hud.onCopyNow = { [weak self] in
            self?.copyCurrentSnapshot(userInitiated: true)
        }
        hud.onSavePNG = { [weak self] in
            self?.finishAndSave()
        }
        hud.onDone = { [weak self] in
            self?.finishAndCopy()
        }
        hud.onCancel = { [weak self] in
            self?.cancel()
        }

        overlay.orderFrontRegardless()
        hud.orderFrontRegardless()
        preview?.orderFrontRegardless()

        self.overlayWindow = overlay
        self.hudPanel = hud
        self.previewPanel = preview

        // Register temporary global Return / Escape shortcuts so the user can finish or cancel
        // while keeping focus inside Safari, Chrome, Slack, etc.
        doneHotKeyID = HotKeyManager.shared.register(keyCode: UInt32(kVK_Return), modifiers: 0) { [weak self] in
            self?.finishAndCopy()
        }
        escapeHotKeyID = HotKeyManager.shared.register(keyCode: UInt32(kVK_Escape), modifiers: 0) { [weak self] in
            self?.cancel()
        }

        // Capture initial frame immediately.
        let initialFrame = try await ScreenCaptureService.shared.captureFrame(using: prepared)
        let (initUpdate, initSnapshot) = await worker.processFrame(initialFrame)
        handleStitchResult(update: initUpdate, snapshot: initSnapshot)

        // Immediately copy initial frame if auto-copy-while-scrolling is enabled.
        if preferences.autoCopyWhileScrolling {
            copyCurrentSnapshot(userInitiated: false)
        }

        // Start continuous capture loop (~12 fps).
        captureLoopTask = Task { [weak self] in
            await self?.runCaptureLoop(prepared: prepared)
        }
    }

    func finishAndCopy() {
        guard isRunning else { return }
        stopCaptureLoopAndHotKeys()
        let scale = latestScaleFactor
        let playSound = preferences.playSound
        Task { @MainActor in
            let finalImage = await worker.renderFinalImage()
            teardownUI()
            if let finalImage {
                ClipboardService.copyImage(finalImage, scaleFactor: scale)
                if playSound {
                    ClipboardService.playShutterSound()
                }
                ToastManager.shared.showCopiedToast(image: finalImage, title: "Scroll Capture Copied")
            }
            onSessionEnded?()
        }
    }

    func finishAndSave() {
        guard isRunning else { return }
        stopCaptureLoopAndHotKeys()
        let scale = latestScaleFactor
        Task { @MainActor in
            let finalImage = await worker.renderFinalImage()
            teardownUI()
            if let finalImage {
                ClipboardService.savePNGDialog(finalImage, scaleFactor: scale)
            }
            onSessionEnded?()
        }
    }

    func cancel() {
        guard isRunning else { return }
        stopCaptureLoopAndHotKeys()
        teardownUI()
        onSessionEnded?()
    }

    // MARK: - Capture Loop & Live Stitching

    private func runCaptureLoop(prepared: PreparedCaptureRegion) async {
        while !Task.isCancelled && isRunning {
            let tickStart = ContinuousClock.now
            do {
                let frame = try await ScreenCaptureService.shared.captureFrame(using: prepared)
                if Task.isCancelled || !isRunning { break }
                let (update, snapshot) = await worker.processFrame(frame)
                if Task.isCancelled || !isRunning { break }
                handleStitchResult(update: update, snapshot: snapshot)
                if update == .reachedMaxSize {
                    break
                }
            } catch {
                // Transient frame drop; retry on next tick.
            }

            let elapsed = ContinuousClock.now - tickStart
            let targetInterval = Duration.milliseconds(80)
            if elapsed < targetInterval {
                try? await Task.sleep(for: targetInterval - elapsed)
            }
        }
    }

    private func handleStitchResult(update: StitchUpdate, snapshot: StitchWorker.Snapshot) {
        latestDimensions = (snapshot.totalWidth, snapshot.totalHeight)

        switch update {
        case .initialized(let w, let h):
            hudPanel?.update(width: w, height: h, status: "Scroll inside frame", dotColor: .systemCyan)
            previewPanel?.update(
                strips: snapshot.strips,
                axis: snapshot.axis,
                totalWidth: snapshot.totalWidth,
                totalHeight: snapshot.totalHeight
            )

        case .stitched(_, let totalW, let totalH):
            let statusText = preferences.autoCopyWhileScrolling ? "Stitching & auto-copying…" : "Stitching…"
            hudPanel?.update(width: totalW, height: totalH, status: statusText, dotColor: .systemGreen)
            previewPanel?.update(
                strips: snapshot.strips,
                axis: snapshot.axis,
                totalWidth: totalW,
                totalHeight: totalH
            )
            flashBorder(.stitched, durationMs: 220)
            if preferences.autoCopyWhileScrolling {
                scheduleDebouncedAutoCopy()
            }

        case .noMovement:
            break

        case .scrolledBack:
            hudPanel?.update(
                width: snapshot.totalWidth,
                height: snapshot.totalHeight,
                status: "Scrolled back (keeping capture)",
                dotColor: .systemCyan
            )

        case .tooFastOrMismatch:
            hudPanel?.update(
                width: snapshot.totalWidth,
                height: snapshot.totalHeight,
                status: "Slow down slightly to stitch",
                dotColor: .systemOrange
            )
            flashBorder(.warning, durationMs: 360)

        case .reachedMaxSize:
            hudPanel?.update(
                width: snapshot.totalWidth,
                height: snapshot.totalHeight,
                status: "Max height reached — press Done",
                dotColor: .systemYellow
            )
            if preferences.autoCopyWhileScrolling {
                copyCurrentSnapshot(userInitiated: false)
            }
        }
    }

    private func scheduleDebouncedAutoCopy() {
        autoCopyDebounceTask?.cancel()
        autoCopyDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled, let self, self.isRunning else { return }
            self.copyCurrentSnapshot(userInitiated: false)
        }
    }

    private func copyCurrentSnapshot(userInitiated: Bool) {
        let scale = latestScaleFactor
        let playSound = userInitiated && preferences.playSound
        Task { @MainActor [weak self] in
            guard let self, self.isRunning else { return }
            guard let image = await self.worker.renderFinalImage() else { return }
            guard self.isRunning else { return }
            ClipboardService.copyImage(image, scaleFactor: scale)
            if playSound {
                ClipboardService.playShutterSound()
            }
            self.hudPanel?.update(
                width: image.width,
                height: image.height,
                status: "Copied to clipboard",
                dotColor: .systemGreen
            )
            self.flashBorder(.copied, durationMs: 220)
        }
    }

    private func flashBorder(_ state: ScrollCaptureOverlayWindow.VisualState, durationMs: Int) {
        borderFlashTask?.cancel()
        overlayWindow?.setVisualState(state)
        borderFlashTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(durationMs))
            guard !Task.isCancelled else { return }
            self?.overlayWindow?.setVisualState(.capturing)
        }
    }

    private func stopCaptureLoopAndHotKeys() {
        isRunning = false
        captureLoopTask?.cancel()
        captureLoopTask = nil
        autoCopyDebounceTask?.cancel()
        autoCopyDebounceTask = nil
        borderFlashTask?.cancel()
        borderFlashTask = nil

        HotKeyManager.shared.unregister(doneHotKeyID)
        HotKeyManager.shared.unregister(escapeHotKeyID)
        doneHotKeyID = nil
        escapeHotKeyID = nil
    }

    private func teardownUI() {
        overlayWindow?.orderOut(nil)
        overlayWindow = nil
        hudPanel?.orderOut(nil)
        hudPanel = nil
        previewPanel?.orderOut(nil)
        previewPanel = nil
    }
}
