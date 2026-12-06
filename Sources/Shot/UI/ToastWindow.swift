import AppKit
import CoreGraphics

/// Brief non-activating confirmation toast shown in the bottom-right corner after copying a capture.
@MainActor
final class ToastManager {
    static let shared = ToastManager()

    private var currentWindow: NSPanel?
    private var dismissTask: Task<Void, Never>?

    private init() {}

    func showCopiedToast(image: CGImage, title: String = "Copied to Clipboard") {
        dismissTask?.cancel()
        currentWindow?.orderOut(nil)

        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        let toastSize = NSSize(width: 268, height: 66)
        let origin = CGPoint(
            x: visible.maxX - toastSize.width - 18,
            y: visible.minY + 18
        )

        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: toastSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.alphaValue = 0

        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: toastSize))
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = NSAppearance(named: .darkAqua)
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        panel.contentView = effect

        // Thumbnail preview
        let thumbView = NSImageView()
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbView.wantsLayer = true
        thumbView.layer?.cornerRadius = 6
        thumbView.layer?.masksToBounds = true
        thumbView.layer?.borderWidth = 0.5
        thumbView.layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        thumbView.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.textColor = .white

        let detailLabel = NSTextField(labelWithString: "\(image.width) × \(image.height) px")
        detailLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        detailLabel.textColor = NSColor.white.withAlphaComponent(0.72)

        let checkIcon = NSImageView()
        checkIcon.translatesAutoresizingMaskIntoConstraints = false
        if let sym = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil) {
            checkIcon.image = sym.withSymbolConfiguration(.init(pointSize: 16, weight: .medium))
            checkIcon.contentTintColor = .systemGreen
        }

        let textStack = NSStackView(views: [titleLabel, detailLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        effect.addSubview(thumbView)
        effect.addSubview(textStack)
        effect.addSubview(checkIcon)

        NSLayoutConstraint.activate([
            thumbView.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 10),
            thumbView.centerYAnchor.constraint(equalTo: effect.centerYAnchor),
            thumbView.widthAnchor.constraint(equalToConstant: 46),
            thumbView.heightAnchor.constraint(equalToConstant: 46),

            textStack.leadingAnchor.constraint(equalTo: thumbView.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: effect.centerYAnchor),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: checkIcon.leadingAnchor, constant: -8),

            checkIcon.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -14),
            checkIcon.centerYAnchor.constraint(equalTo: effect.centerYAnchor)
        ])

        panel.orderFrontRegardless()
        currentWindow = panel

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().alphaValue = 1.0
        }

        dismissTask = Task { [weak self, weak panel] in
            try? await Task.sleep(for: .milliseconds(1850))
            guard !Task.isCancelled, let panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                panel.animator().alphaValue = 0.0
            }, completionHandler: {
                Task { @MainActor in
                    panel.orderOut(nil)
                    if self?.currentWindow === panel {
                        self?.currentWindow = nil
                    }
                }
            })
        }
    }
}
