import AppKit

/// Compact non-activating floating HUD anchored below (or above) the active scroll capture area.
@MainActor
final class ScrollCaptureHUDPanel: NSPanel {
    var onCopyNow: (() -> Void)?
    var onSavePNG: (() -> Void)?
    var onDone: (() -> Void)?
    var onCancel: (() -> Void)?

    private let dotView = NSView()
    private let sizeLabel = NSTextField(labelWithString: "Preparing…")
    private let statusLabel = NSTextField(labelWithString: "Scroll inside frame")

    init(anchorRect: CGRect) {
        let hudSize = NSSize(width: 416, height: 48)
        let origin = Self.computeOrigin(for: hudSize, anchorRect: anchorRect)
        super.init(
            contentRect: NSRect(origin: origin, size: hudSize),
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

        setupUI(size: hudSize)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func update(width: Int, height: Int, status: String, dotColor: NSColor) {
        sizeLabel.stringValue = "\(width) × \(height) px"
        statusLabel.stringValue = status
        dotView.layer?.backgroundColor = dotColor.cgColor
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

        // Status indicator dot
        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4.5
        dotView.layer?.backgroundColor = NSColor.systemCyan.cgColor

        // Info stack (dimensions + status)
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        sizeLabel.textColor = .white
        sizeLabel.lineBreakMode = .byTruncatingTail

        statusLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        statusLabel.textColor = NSColor.white.withAlphaComponent(0.72)
        statusLabel.lineBreakMode = .byTruncatingTail

        let textStack = NSStackView(views: [sizeLabel, statusLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        // Action buttons
        let copyBtn = makeButton(title: "Copy", symbol: "doc.on.doc", primary: false, action: #selector(copyButtonTapped))
        let saveBtn = makeButton(title: nil, symbol: "square.and.arrow.down", primary: false, tooltip: "Save as PNG", action: #selector(saveButtonTapped))
        let doneBtn = makeButton(title: "Done ↵", symbol: nil, primary: true, action: #selector(doneButtonTapped))
        let cancelBtn = makeButton(title: nil, symbol: "xmark", primary: false, tooltip: "Cancel (Esc)", action: #selector(cancelButtonTapped))

        let row = NSStackView(views: [dotView, textStack, copyBtn, saveBtn, doneBtn, cancelBtn])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        effect.addSubview(row)

        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 9),
            dotView.heightAnchor.constraint(equalToConstant: 9),
            textStack.widthAnchor.constraint(greaterThanOrEqualToConstant: 125),
            row.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -10),
            row.centerYAnchor.constraint(equalTo: effect.centerYAnchor)
        ])
    }

    private func makeButton(
        title: String?,
        symbol: String?,
        primary: Bool,
        tooltip: String? = nil,
        action: Selector
    ) -> NSButton {
        let button = NSButton(frame: .zero)
        button.target = self
        button.action = action
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
        button.toolTip = tooltip
        button.translatesAutoresizingMaskIntoConstraints = false

        if let title {
            button.title = title
            button.font = .systemFont(ofSize: 12, weight: primary ? .semibold : .medium)
            button.contentTintColor = .white
        }
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title ?? tooltip) {
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
            button.image = img.withSymbolConfiguration(config)
            button.imagePosition = title == nil ? .imageOnly : .imageLeading
            button.contentTintColor = .white
        }

        if primary {
            button.layer?.backgroundColor = NSColor.systemBlue.cgColor
        } else {
            button.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        }

        let minWidth: CGFloat = title == nil ? 28 : (primary ? 72 : 66)
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: 28),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth)
        ])
        return button
    }

    @objc private func copyButtonTapped() { onCopyNow?() }
    @objc private func saveButtonTapped() { onSavePNG?() }
    @objc private func doneButtonTapped() { onDone?() }
    @objc private func cancelButtonTapped() { onCancel?() }

    private static func computeOrigin(for hudSize: NSSize, anchorRect: CGRect) -> CGPoint {
        let screenFrame = NSScreen.screens
            .first(where: { $0.frame.contains(CGPoint(x: anchorRect.midX, y: anchorRect.midY)) })?
            .visibleFrame ?? NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let gap: CGFloat = 14
        var x = anchorRect.midX - hudSize.width / 2
        x = max(screenFrame.minX + 12, min(screenFrame.maxX - hudSize.width - 12, x))

        // Prefer below capture frame; flip above if near bottom edge.
        var y = anchorRect.minY - hudSize.height - gap
        if y < screenFrame.minY + 10 {
            y = anchorRect.maxY + gap
        }
        if y + hudSize.height > screenFrame.maxY - 10 {
            y = screenFrame.minY + 18
        }

        return CGPoint(x: round(x), y: round(y))
    }
}
