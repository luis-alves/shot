import AppKit
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case permissionDenied
    case displayNotFound
    case emptyRegion
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Screen Recording permission is required. Enable Shot in System Settings → Privacy & Security → Screen & System Audio Recording."
        case .displayNotFound:
            return "Could not match the selected region to an active display."
        case .emptyRegion:
            return "The selected region is too small to capture."
        case .captureFailed(let message):
            return "Screen capture failed: \(message)"
        }
    }
}

struct PreparedCaptureRegion: @unchecked Sendable {
    let filter: SCContentFilter
    let configuration: SCStreamConfiguration
    let scaleFactor: CGFloat
    let appKitRect: CGRect
}

@MainActor
final class ScreenCaptureService {
    static let shared = ScreenCaptureService()

    private init() {}

    func hasPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    func requestPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Converts an AppKit global rect (bottom-left primary screen origin) into CoreGraphics global coords (top-left primary screen origin).
    func appKitToCGRect(_ rect: CGRect) -> CGRect {
        let primaryHeight = primaryScreenHeight()
        return CGRect(
            x: rect.origin.x,
            y: primaryHeight - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    private func primaryScreenHeight() -> CGFloat {
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            return primary.frame.height
        }
        return NSScreen.screens.first?.frame.height ?? 0
    }

    private func screenContaining(appKitRect: CGRect) -> NSScreen? {
        let center = CGPoint(x: appKitRect.midX, y: appKitRect.midY)
        if let hit = NSScreen.screens.first(where: { $0.frame.contains(center) }) {
            return hit
        }
        return NSScreen.screens.max { a, b in
            a.frame.intersection(appKitRect).area < b.frame.intersection(appKitRect).area
        }
    }

    private func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(number.uint32Value)
    }

    /// Prepares a cached ScreenCaptureKit filter & configuration excluding Shot's own windows.
    func prepareRegion(appKitRect: CGRect) async throws -> PreparedCaptureRegion {
        guard appKitRect.width >= 4, appKitRect.height >= 4 else {
            throw CaptureError.emptyRegion
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            if !hasPermission() {
                throw CaptureError.permissionDenied
            }
            throw CaptureError.captureFailed(error.localizedDescription)
        }

        guard let targetScreen = screenContaining(appKitRect: appKitRect),
              let targetDisplayID = displayID(for: targetScreen),
              let scDisplay = content.displays.first(where: { $0.displayID == targetDisplayID }) else {
            throw CaptureError.displayNotFound
        }

        let clippedAppKit = appKitRect.intersection(targetScreen.frame)
        guard clippedAppKit.width >= 4, clippedAppKit.height >= 4 else {
            throw CaptureError.emptyRegion
        }

        let cgGlobal = appKitToCGRect(clippedAppKit)
        let displayFrame = scDisplay.frame
        let localSourceRect = CGRect(
            x: max(0, cgGlobal.origin.x - displayFrame.origin.x),
            y: max(0, cgGlobal.origin.y - displayFrame.origin.y),
            width: min(cgGlobal.width, displayFrame.width - max(0, cgGlobal.origin.x - displayFrame.origin.x)),
            height: min(cgGlobal.height, displayFrame.height - max(0, cgGlobal.origin.y - displayFrame.origin.y))
        )

        guard localSourceRect.width >= 4, localSourceRect.height >= 4 else {
            throw CaptureError.emptyRegion
        }

        let scale = targetScreen.backingScaleFactor
        let myPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { $0.processID == myPID }
        let filter = SCContentFilter(
            display: scDisplay,
            excludingApplications: excludedApps,
            exceptingWindows: []
        )

        let config = SCStreamConfiguration()
        config.sourceRect = localSourceRect
        config.width = max(1, Int(round(localSourceRect.width * scale)))
        config.height = max(1, Int(round(localSourceRect.height * scale)))
        config.scalesToFit = false
        config.showsCursor = false
        config.captureResolution = .best
        config.pixelFormat = kCVPixelFormatType_32BGRA

        return PreparedCaptureRegion(
            filter: filter,
            configuration: config,
            scaleFactor: scale,
            appKitRect: clippedAppKit
        )
    }

    /// Captures a single frame for a prepared region.
    nonisolated func captureFrame(using prepared: PreparedCaptureRegion) async throws -> CGImage {
        try await SCScreenshotManager.captureImage(
            contentFilter: prepared.filter,
            configuration: prepared.configuration
        )
    }

    /// One-shot capture of an AppKit global rectangle.
    func captureOnce(appKitRect: CGRect) async throws -> (image: CGImage, scaleFactor: CGFloat) {
        let prepared = try await prepareRegion(appKitRect: appKitRect)
        let image = try await captureFrame(using: prepared)
        return (image, prepared.scaleFactor)
    }
}

private extension CGRect {
    var area: CGFloat {
        isNull || isEmpty ? 0 : width * height
    }
}
