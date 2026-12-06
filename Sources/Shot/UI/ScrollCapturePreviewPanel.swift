import AppKit
import CoreGraphics
import ShotCore

/// Translucent floating preview panel positioned beside the scroll capture frame.
/// Renders stitched strips directly without re-compositing huge bitmaps on every frame.
@MainActor
final class ScrollCapturePreviewPanel: NSPanel {
    private let headerLabel = NSTextField(labelWithString: "LIVE PREVIEW")
    private let metaLabel = NSTextField(labelWithString: "")
    private let previewView = StitchedStripsView()

    init?(anchorRect: CGRect) {
        let screenFrame = NSScreen.screens
            .first(where: { $0.frame.contains(CGPoint(x: anchorRect.midX, y: anchorRect.midY)) })?
            .visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let panelWidth: CGFloat = 210
        let panelHeight: CGFloat = min(max(240, anchorRect.height), min(520, screenFrame.height - 80))
        let gap: CGFloat = 16

        let rightSpace = screenFrame.maxX - anchorRect.maxX - gap - 10
        let leftSpace = anchorRect.minX - screenFrame.minX - gap - 10

        let x: CGFloat
        if rightSpace >= panelWidth {
            x = anchorRect.maxX + gap
        } else if leftSpace >= panelWidth {
            x = anchorRect.minX - gap - panelWidth
        } else if rightSpace >= 140 {
            x = screenFrame.maxX - min(panelWidth, rightSpace) - 10
        } else if leftSpace >= 140 {
            x = screenFrame.minX + 10
        } else {
            // Very wide capture area — skip preview panel to avoid overlapping capture area.
            return nil
        }

        var y = anchorRect.maxY - panelHeight
        y = max(screenFrame.minY + 16, min(screenFrame.maxY - panelHeight - 16, y))

        super.init(
            contentRect: NSRect(x: round(x), y: round(y), width: panelWidth, height: round(panelHeight)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.hidesOnDeactivate = false
        self.isMovableByWindowBackground = true

        setupUI(size: NSSize(width: panelWidth, height: round(panelHeight)))
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func update(strips: [CGImage], axis: ScrollAxis, totalWidth: Int, totalHeight: Int) {
        metaLabel.stringValue = "\(totalWidth)×\(totalHeight)"
        previewView.update(strips: strips, axis: axis, totalWidth: totalWidth, totalHeight: totalHeight)
    }

    private func setupUI(size: NSSize) {
        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.15).cgColor
        contentView = effect

        headerLabel.font = .systemFont(ofSize: 9.5, weight: .bold)
        headerLabel.textColor = NSColor.white.withAlphaComponent(0.6)
        headerLabel.translatesAutoresizingMaskIntoConstraints = false

        metaLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        metaLabel.textColor = NSColor.white.withAlphaComponent(0.85)
        metaLabel.alignment = .right
        metaLabel.translatesAutoresizingMaskIntoConstraints = false

        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.wantsLayer = true
        previewView.layer?.cornerRadius = 6
        previewView.layer?.masksToBounds = true
        previewView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor

        effect.addSubview(headerLabel)
        effect.addSubview(metaLabel)
        effect.addSubview(previewView)

        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: effect.topAnchor, constant: 9),
            headerLabel.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 10),

            metaLabel.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            metaLabel.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -10),

            previewView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 7),
            previewView.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 8),
            previewView.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -8),
            previewView.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -8)
        ])
    }
}

@MainActor
private final class StitchedStripsView: NSView {
    private var strips: [CGImage] = []
    private var axis: ScrollAxis = .vertical
    private var totalW: Int = 0
    private var totalH: Int = 0

    func update(strips: [CGImage], axis: ScrollAxis, totalWidth: Int, totalHeight: Int) {
        self.strips = strips
        self.axis = axis
        self.totalW = totalWidth
        self.totalH = totalHeight
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !strips.isEmpty, totalW > 0, totalH > 0, let ctx = NSGraphicsContext.current?.cgContext else {
            return
        }

        ctx.interpolationQuality = .medium
        let insetBounds = bounds.insetBy(dx: 4, dy: 4)
        guard insetBounds.width > 4, insetBounds.height > 4 else { return }

        if axis == .horizontal {
            // Fit height or show trailing end cleanly
            let scale = min(insetBounds.height / CGFloat(totalH), insetBounds.width / CGFloat(totalW))
            let drawW = CGFloat(totalW) * scale
            let drawH = CGFloat(totalH) * scale
            let originX = insetBounds.midX - drawW / 2
            let originY = insetBounds.midY - drawH / 2
            var cursorX: CGFloat = 0
            for strip in strips {
                let sw = CGFloat(strip.width) * scale
                ctx.draw(strip, in: CGRect(x: originX + cursorX, y: originY, width: sw, height: drawH))
                cursorX += sw
            }
        } else {
            // Fit full width when reasonable, or fit entire tall height when it gets very tall.
            let fitWidthScale = insetBounds.width / CGFloat(totalW)
            let fitHeightScale = insetBounds.height / CGFloat(totalH)
            let scale = min(fitWidthScale, fitHeightScale)
            let drawW = CGFloat(totalW) * scale
            let drawH = CGFloat(totalH) * scale
            let originX = insetBounds.midX - drawW / 2
            let originY = insetBounds.maxY - drawH

            var yFromTop: CGFloat = 0
            for strip in strips {
                let sh = CGFloat(strip.height) * scale
                let cgY = originY + drawH - yFromTop - sh
                ctx.draw(strip, in: CGRect(x: originX, y: cgY, width: drawW, height: sh))
                yFromTop += sh
            }
        }
    }
}
