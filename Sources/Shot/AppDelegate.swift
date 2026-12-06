import AppKit
import Carbon.HIToolbox
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()

    private let selectionController = RegionSelectionController()
    private var activeScrollSession: ScrollCaptureSession?

    private var scrollHotKeyID: UInt32?
    private var quickCopyHotKeyID: UInt32?

    private let autoCopyDefaultsKey = "Shot.autoCopyWhileScrolling"
    private let playSoundDefaultsKey = "Shot.playShutterSound"

    private var autoCopyWhileScrolling: Bool {
        get {
            if UserDefaults.standard.object(forKey: autoCopyDefaultsKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: autoCopyDefaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: autoCopyDefaultsKey)
        }
    }

    private var playShutterSound: Bool {
        get {
            if UserDefaults.standard.object(forKey: playSoundDefaultsKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: playSoundDefaultsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: playSoundDefaultsKey)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        registerGlobalHotKeys()
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotKeyManager.shared.unregisterAll()
    }

    // MARK: - Menu Bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon(capturing: false)

        statusMenu.delegate = self
        statusItem.menu = statusMenu
        rebuildMenu()
    }

    private func updateStatusIcon(capturing: Bool) {
        guard let button = statusItem?.button else { return }
        let symbolName = capturing ? "record.circle.fill" : "camera.viewfinder"
        let desc = capturing ? "Shot — Scroll Capturing" : "Shot"
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: desc) {
            let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
            let configured = image.withSymbolConfiguration(config) ?? image
            configured.isTemplate = !capturing
            button.image = configured
            button.contentTintColor = capturing ? .systemCyan : nil
        } else {
            button.title = capturing ? "●" : "Shot"
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu()
    }

    private func rebuildMenu() {
        statusMenu.removeAllItems()

        if activeScrollSession != nil {
            let finishItem = NSMenuItem(title: "Finish & Copy Scroll Capture", action: #selector(finishActiveScroll), keyEquivalent: "")
            finishItem.target = self
            statusMenu.addItem(finishItem)

            let cancelItem = NSMenuItem(title: "Cancel Scroll Capture", action: #selector(cancelActiveScroll), keyEquivalent: "")
            cancelItem.target = self
            statusMenu.addItem(cancelItem)

            statusMenu.addItem(.separator())
        }

        let scrollItem = NSMenuItem(title: "Scroll Capture", action: #selector(triggerScrollCapture), keyEquivalent: "X")
        scrollItem.keyEquivalentModifierMask = [.command, .shift]
        scrollItem.target = self
        scrollItem.image = NSImage(systemSymbolName: "arrow.up.and.down.text.horizontal", accessibilityDescription: nil)
        statusMenu.addItem(scrollItem)

        let areaItem = NSMenuItem(title: "Copy Area Screenshot", action: #selector(triggerQuickCopy), keyEquivalent: "2")
        areaItem.keyEquivalentModifierMask = [.command, .shift]
        areaItem.target = self
        areaItem.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: nil)
        statusMenu.addItem(areaItem)

        statusMenu.addItem(.separator())

        let autoCopyItem = NSMenuItem(title: "Auto-Copy While Scrolling", action: #selector(toggleAutoCopy), keyEquivalent: "")
        autoCopyItem.target = self
        autoCopyItem.state = autoCopyWhileScrolling ? .on : .off
        statusMenu.addItem(autoCopyItem)

        let soundItem = NSMenuItem(title: "Play Shutter Sound", action: #selector(togglePlaySound), keyEquivalent: "")
        soundItem.target = self
        soundItem.state = playShutterSound ? .on : .off
        statusMenu.addItem(soundItem)

        statusMenu.addItem(.separator())

        let hasPermission = ScreenCaptureService.shared.hasPermission()
        let permTitle = hasPermission
            ? "Screen Recording: Allowed"
            : "Grant Screen Recording Permission…"
        let permItem = NSMenuItem(title: permTitle, action: #selector(openPermissionSettings), keyEquivalent: "")
        permItem.target = self
        permItem.image = NSImage(
            systemSymbolName: hasPermission ? "checkmark.shield" : "exclamationmark.triangle",
            accessibilityDescription: nil
        )
        statusMenu.addItem(permItem)

        statusMenu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Shot", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        statusMenu.addItem(quitItem)
    }

    // MARK: - Global Hotkeys

    private func registerGlobalHotKeys() {
        let cmdShift = UInt32(cmdKey | shiftKey)

        // Cmd+Shift+X: Scroll Capture (or finish if already capturing)
        scrollHotKeyID = HotKeyManager.shared.register(keyCode: UInt32(kVK_ANSI_X), modifiers: cmdShift) { [weak self] in
            guard let self else { return }
            if let session = self.activeScrollSession {
                session.finishAndCopy()
            } else {
                self.startSelection(mode: .scrollCapture)
            }
        }

        // Cmd+Shift+2: Quick Area Screenshot (copy to clipboard)
        quickCopyHotKeyID = HotKeyManager.shared.register(keyCode: UInt32(kVK_ANSI_2), modifiers: cmdShift) { [weak self] in
            self?.startSelection(mode: .quickCopy)
        }
    }

    // MARK: - Menu Actions

    @objc private func triggerScrollCapture() {
        startSelection(mode: .scrollCapture)
    }

    @objc private func triggerQuickCopy() {
        startSelection(mode: .quickCopy)
    }

    @objc private func finishActiveScroll() {
        activeScrollSession?.finishAndCopy()
    }

    @objc private func cancelActiveScroll() {
        activeScrollSession?.cancel()
    }

    @objc private func toggleAutoCopy() {
        autoCopyWhileScrolling.toggle()
        rebuildMenu()
    }

    @objc private func togglePlaySound() {
        playShutterSound.toggle()
        rebuildMenu()
    }

    @objc private func openPermissionSettings() {
        ScreenCaptureService.shared.requestPermission()
        ScreenCaptureService.shared.openScreenRecordingSettings()
    }

    @objc private func quitApp() {
        activeScrollSession?.cancel()
        NSApp.terminate(nil)
    }

    // MARK: - Capture Flow

    private func startSelection(mode: CaptureMode) {
        if activeScrollSession != nil {
            activeScrollSession?.cancel()
        }

        if !ScreenCaptureService.shared.hasPermission() {
            ScreenCaptureService.shared.requestPermission()
            showPermissionAlert()
            return
        }

        selectionController.beginSelection(mode: mode) { [weak self] result in
            guard let self, let result else { return }
            switch result.mode {
            case .quickCopy:
                self.performQuickCopy(rect: result.rect)
            case .scrollCapture:
                self.startScrollCapture(rect: result.rect)
            }
        }
    }

    private func performQuickCopy(rect: CGRect) {
        let shouldPlaySound = playShutterSound
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            do {
                let (image, scale) = try await ScreenCaptureService.shared.captureOnce(appKitRect: rect)
                ClipboardService.copyImage(image, scaleFactor: scale)
                if shouldPlaySound {
                    ClipboardService.playShutterSound()
                }
                ToastManager.shared.showCopiedToast(image: image, title: "Copied to Clipboard")
            } catch {
                self.handleCaptureError(error)
            }
        }
    }

    private func startScrollCapture(rect: CGRect) {
        let prefs = ScrollCaptureSession.Preferences(
            autoCopyWhileScrolling: autoCopyWhileScrolling,
            playSound: playShutterSound
        )
        let session = ScrollCaptureSession(appKitRect: rect, preferences: prefs)
        session.onSessionEnded = { [weak self] in
            self?.activeScrollSession = nil
            self?.updateStatusIcon(capturing: false)
            self?.rebuildMenu()
        }

        activeScrollSession = session
        updateStatusIcon(capturing: true)
        rebuildMenu()

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            do {
                try await session.start()
            } catch {
                session.cancel()
                self.handleCaptureError(error)
            }
        }
    }

    private func handleCaptureError(_ error: Error) {
        if case CaptureError.permissionDenied = error {
            showPermissionAlert()
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Capture Failed"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Screen Recording Permission Needed"
        alert.informativeText = "Enable Shot in System Settings → Privacy & Security → Screen & System Audio Recording, then try again."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            ScreenCaptureService.shared.openScreenRecordingSettings()
        }
    }
}
