import AppKit
import Carbon.HIToolbox
import CoreGraphics

enum CaptureMode: Sendable {
    case scrollCapture
    case quickCopy
}

struct SelectionResult: Sendable {
    let rect: CGRect // AppKit global coordinates
    let mode: CaptureMode
}

@MainActor
final class RegionSelectionController {
    private var windows: [SelectionWindow] = []
    private var onComplete: ((SelectionResult?) -> Void)?
    private var mode: CaptureMode = .scrollCapture
    private var escapeHotKeyID: UInt32?
    private var keyMonitor: Any?
    private var isActive = false

    func beginSelection(mode: CaptureMode, completion: @escaping (SelectionResult?) -> Void) {
        cancel(notify: false)

        self.mode = mode
        self.onComplete = completion
        self.isActive = true

        for screen in NSScreen.screens {
            let window = SelectionWindow(screen: screen, mode: mode)
            window.onSelectionFinished = { [weak self] globalRect, optionHeld in
                guard let self, self.isActive else { return }
                let resolvedMode: CaptureMode = (self.mode == .quickCopy && optionHeld) ? .scrollCapture : self.mode
                self.finish(with: SelectionResult(rect: globalRect, mode: resolvedMode))
            }
            window.onCancel = { [weak self] in
                self?.cancel(notify: true)
            }
            window.orderFrontRegardless()
            windows.append(window)
        }

        // Activate so key events & crosshair cursor respond immediately.
        NSApp.activate(ignoringOtherApps: true)
        if let mouseScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }),
           let targetWindow = windows.first(where: { $0.frame.equalTo(mouseScreen.frame) }) {
            targetWindow.makeKeyAndOrderFront(nil)
        } else {
            windows.first?.makeKeyAndOrderFront(nil)
        }

        NSCursor.crosshair.push()

        escapeHotKeyID = HotKeyManager.shared.register(keyCode: UInt32(kVK_Escape), modifiers: 0) { [weak self] in
            self?.cancel(notify: true)
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == UInt16(kVK_Escape) {
                self?.cancel(notify: true)
                return nil
            }
            return event
        }
    }

    func cancel(notify: Bool = true) {
        guard isActive || !windows.isEmpty else { return }
        let callback = onComplete
        cleanup()
        if notify {
            callback?(nil)
        }
    }

    private func finish(with result: SelectionResult) {
        let callback = onComplete
        cleanup()
        callback?(result)
    }

    private func cleanup() {
        isActive = false
        onComplete = nil
        HotKeyManager.shared.unregister(escapeHotKeyID)
        escapeHotKeyID = nil
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        NSCursor.pop()
        for window in windows {
            window.orderOut(nil)
        }
        windows.removeAll()
    }
}

// MARK: - SelectionWindow & SelectionView

@MainActor
private final class SelectionWindow: NSWindow {
    var onSelectionFinished: ((CGRect, Bool) -> Void)?
    var onCancel: (() -> Void)?

    private let selectionView: RegionSelectionView

    init(screen: NSScreen, mode: CaptureMode) {
        self.selectionView = RegionSelectionView(frame: CGRect(origin: .zero, size: screen.frame.size), mode: mode)
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.level = .screenSaver
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.contentView = selectionView

        selectionView.onComplete = { [weak self] localRect, optionHeld in
            guard let self else { return }
            let globalRect = CGRect(
                x: self.frame.origin.x + localRect.origin.x,
                y: self.frame.origin.y + localRect.origin.y,
                width: localRect.width,
                height: localRect.height
            )
            self.onSelectionFinished?(globalRect, optionHeld)
        }
        selectionView.onCancel = { [weak self] in
            self?.onCancel?()
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) {
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }
}

@MainActor
private final class RegionSelectionView: NSView {
    let mode: CaptureMode
    var onComplete: ((CGRect, Bool) -> Void)?
    var onCancel: (() -> Void)?

    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?
    private var hoverPoint: CGPoint?

    init(frame: NSRect, mode: CaptureMode) {
        self.mode = mode
        super.init(frame: frame)
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .cursorUpdate, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func mouseMoved(with event: NSEvent) {
        hoverPoint = convert(event.locationInWindow, from: nil)
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        dragStart = p
        dragCurrent = p
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        dragCurrent = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let rect = currentSelectionRect else {
            dragStart = nil
            dragCurrent = nil
            needsDisplay = true
            return
        }
        dragStart = nil
        dragCurrent = nil
        if rect.width >= 16 && rect.height >= 16 {
            let optionHeld = event.modifierFlags.contains(.option)
            onComplete?(rect.integral, optionHeld)
        } else {
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    private var currentSelectionRect: CGRect? {
        guard let start = dragStart, let current = dragCurrent else { return nil }
        let x = min(start.x, current.x)
        let y = min(start.y, current.y)
        let w = abs(current.x - start.x)
        let h = abs(current.y - start.y)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Dimmed backdrop with punched-out selection cutout.
        let dimColor = NSColor.black.withAlphaComponent(0.30)
        if let rect = currentSelectionRect, rect.width > 1, rect.height > 1 {
            let path = NSBezierPath(rect: bounds)
            path.append(NSBezierPath(rect: rect))
            path.windingRule = .evenOdd
            dimColor.setFill()
            path.fill()

            // Crisp selection border
            let accent = mode == .scrollCapture ? NSColor.systemCyan : NSColor.white
            accent.setStroke()
            let border = NSBezierPath(rect: rect.insetBy(dx: -0.75, dy: -0.75))
            border.lineWidth = 1.5
            border.stroke()

            // Subtle corner L-handles
            drawCornerHandles(for: rect, color: .white)

            // Live pixel dimension pill
            let scale = window?.backingScaleFactor ?? 2.0
            let pxW = Int(round(rect.width * scale))
            let pxH = Int(round(rect.height * scale))
            let badgeText = "\(pxW) × \(pxH) px"
            drawPill(
                text: badgeText,
                near: CGPoint(x: rect.maxX, y: rect.minY - 26),
                alignment: .right
            )
        } else {
            dimColor.setFill()
            bounds.fill()
        }

        // Top-center instruction banner
        let hint = mode == .scrollCapture
            ? "Scroll Capture  •  Drag to select area  •  Esc to cancel"
            : "Copy Area  •  Drag to copy  •  Hold ⌥ for scroll  •  Esc to cancel"
        drawPill(
            text: hint,
            near: CGPoint(x: bounds.midX, y: bounds.maxY - 56),
            alignment: .center
        )
    }

    private func drawCornerHandles(for rect: CGRect, color: NSColor) {
        let len: CGFloat = min(14, min(rect.width, rect.height) * 0.25)
        guard len >= 4 else { return }
        let path = NSBezierPath()
        path.lineWidth = 2.5
        path.lineCapStyle = .round

        // Top-left
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY - len))
        path.line(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.line(to: CGPoint(x: rect.minX + len, y: rect.maxY))
        // Top-right
        path.move(to: CGPoint(x: rect.maxX - len, y: rect.maxY))
        path.line(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.line(to: CGPoint(x: rect.maxX, y: rect.maxY - len))
        // Bottom-left
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + len))
        path.line(to: CGPoint(x: rect.minX, y: rect.minY))
        path.line(to: CGPoint(x: rect.minX + len, y: rect.minY))
        // Bottom-right
        path.move(to: CGPoint(x: rect.maxX - len, y: rect.minY))
        path.line(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.line(to: CGPoint(x: rect.maxX, y: rect.minY + len))

        color.setStroke()
        path.stroke()
    }

    private enum PillAlignment { case center, right }

    private func drawPill(text: String, near anchor: CGPoint, alignment: PillAlignment) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let textSize = str.size()
        let padX: CGFloat = 12
        let padY: CGFloat = 6
        let pillW = textSize.width + padX * 2
        let pillH = textSize.height + padY * 2

        var x = alignment == .center ? (anchor.x - pillW / 2) : (anchor.x - pillW)
        var y = anchor.y
        x = max(12, min(bounds.width - pillW - 12, x))
        y = max(12, min(bounds.height - pillH - 12, y))

        let pillRect = CGRect(x: x, y: y, width: pillW, height: pillH)
        let bg = NSBezierPath(roundedRect: pillRect, xRadius: pillH / 2, yRadius: pillH / 2)
        NSColor.black.withAlphaComponent(0.75).setFill()
        bg.fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        bg.lineWidth = 1
        bg.stroke()

        str.draw(at: CGPoint(x: pillRect.origin.x + padX, y: pillRect.origin.y + padY))
    }
}
