import AppKit

/// Click-through border overlay drawn around the outside of the active scroll capture area.
/// Excluded from ScreenCaptureKit automatically (same PID), and `ignoresMouseEvents = true`
/// so all mouse and trackpad scroll events pass directly to the underlying app.
@MainActor
final class ScrollCaptureOverlayWindow: NSWindow {
    enum VisualState {
        case capturing
        case stitched
        case copied
        case warning
    }

    private let borderView: CaptureFrameBorderView
    private static let padding: CGFloat = 6

    init(captureRect: CGRect) {
        let expanded = captureRect.insetBy(dx: -Self.padding, dy: -Self.padding)
        self.borderView = CaptureFrameBorderView(
            frame: CGRect(origin: .zero, size: expanded.size),
            padding: Self.padding
        )
        super.init(
            contentRect: expanded,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.ignoresMouseEvents = true
        self.level = .floating
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.contentView = borderView
    }

    func setVisualState(_ state: VisualState) {
        borderView.visualState = state
    }
}

@MainActor
private final class CaptureFrameBorderView: NSView {
    let padding: CGFloat
    var visualState: ScrollCaptureOverlayWindow.VisualState = .capturing {
        didSet { needsDisplay = true }
    }

    init(frame: NSRect, padding: CGFloat) {
        self.padding = padding
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let strokeColor: NSColor
        let lineWidth: CGFloat
        switch visualState {
        case .capturing:
            strokeColor = NSColor.systemCyan
            lineWidth = 2.5
        case .stitched:
            strokeColor = NSColor.systemGreen
            lineWidth = 3.0
        case .copied:
            strokeColor = NSColor.white
            lineWidth = 3.0
        case .warning:
            strokeColor = NSColor.systemOrange
            lineWidth = 3.0
        }

        // Draw right outside the capture region so pixels inside are never obscured.
        let rect = bounds.insetBy(dx: padding - lineWidth / 2 - 0.5, dy: padding - lineWidth / 2 - 0.5)

        // Subtle dark outer halo for contrast on bright backgrounds.
        let haloPath = NSBezierPath(roundedRect: rect.insetBy(dx: -1.5, dy: -1.5), xRadius: 5, yRadius: 5)
        NSColor.black.withAlphaComponent(0.45).setStroke()
        haloPath.lineWidth = lineWidth + 2
        haloPath.stroke()

        let borderPath = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
        strokeColor.setStroke()
        borderPath.lineWidth = lineWidth
        borderPath.stroke()
    }
}
