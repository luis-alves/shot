import AppKit

@MainActor
private func launchShotApp() {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}

launchShotApp()
