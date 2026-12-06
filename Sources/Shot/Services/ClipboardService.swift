import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum ClipboardService {
    /// Encodes a `CGImage` to PNG bytes with proper Retina DPI metadata.
    static func pngData(from cgImage: CGImage, scaleFactor: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let dpi = 72.0 * max(1.0, Double(scaleFactor))
        let properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi
        ]
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return data as Data
    }

    /// Copies the image to the macOS clipboard as crisp PNG + TIFF-backed NSImage.
    @discardableResult
    static func copyImage(_ cgImage: CGImage, scaleFactor: CGFloat) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        let pointSize = NSSize(
            width: CGFloat(cgImage.width) / max(1.0, scaleFactor),
            height: CGFloat(cgImage.height) / max(1.0, scaleFactor)
        )
        let nsImage = NSImage(cgImage: cgImage, size: pointSize)

        var success = false
        if let png = pngData(from: cgImage, scaleFactor: scaleFactor) {
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            if let tiff = nsImage.tiffRepresentation {
                item.setData(tiff, forType: .tiff)
            }
            success = pasteboard.writeObjects([item])
        }
        if !success {
            success = pasteboard.writeObjects([nsImage])
        }
        return success
    }

    /// Prompts the user to save the captured image as a PNG file.
    static func savePNGDialog(_ cgImage: CGImage, scaleFactor: CGFloat) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        panel.nameFieldStringValue = "Shot-\(formatter.string(from: Date())).png"

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        if let data = pngData(from: cgImage, scaleFactor: scaleFactor) {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Plays a subtle macOS shutter/confirmation sound if enabled.
    static func playShutterSound() {
        let systemGrabPath = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Grab.aif"
        if FileManager.default.fileExists(atPath: systemGrabPath),
           let sound = NSSound(contentsOfFile: systemGrabPath, byReference: true) {
            sound.volume = 0.45
            sound.play()
        } else if let sound = NSSound(named: NSSound.Name("Pop")) {
            sound.volume = 0.4
            sound.play()
        }
    }
}
