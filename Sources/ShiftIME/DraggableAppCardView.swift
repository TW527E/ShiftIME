import AppKit
import SwiftUI

struct DraggableAppCardRepresentable: NSViewRepresentable {
    let bundleURL: URL
    let appIcon: NSImage
    let title: String
    let subtitle: String

    func makeNSView(context: Context) -> DraggableAppDragView {
        DraggableAppDragView(bundleURL: bundleURL, appIcon: appIcon, title: title, subtitle: subtitle)
    }

    func updateNSView(_ nsView: DraggableAppDragView, context: Context) {
        nsView.update(bundleURL: bundleURL, appIcon: appIcon, title: title, subtitle: subtitle)
    }
}

@MainActor
final class DraggableAppDragView: NSView, NSDraggingSource {
    private var bundleURL: URL
    private var appIcon: NSImage
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "按住並拖曳")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private var mouseDownPoint: NSPoint?

    init(bundleURL: URL, appIcon: NSImage, title: String, subtitle: String) {
        self.bundleURL = bundleURL
        self.appIcon = appIcon
        super.init(frame: .zero)
        setupUI(title: title, subtitle: subtitle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    func update(bundleURL: URL, appIcon: NSImage, title: String, subtitle: String) {
        self.bundleURL = bundleURL
        self.appIcon = appIcon
        iconView.image = appIcon
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        let current = convert(event.locationInWindow, from: nil)
        let start = mouseDownPoint ?? current
        let distance = hypot(current.x - start.x, current.y - start.y)
        guard distance >= 3 else { return }
        mouseDownPoint = nil

        let draggingItem = NSDraggingItem(pasteboardWriter: bundleURL as NSURL)
        let previewSize = NSSize(width: 56, height: 56)
        let previewFrame = NSRect(
            x: current.x - previewSize.width / 2,
            y: current.y - previewSize.height / 2,
            width: previewSize.width,
            height: previewSize.height
        )
        let previewImage = NSImage(size: previewSize, flipped: false) { rect in
            self.appIcon.draw(in: rect)
            return true
        }
        draggingItem.setDraggingFrame(previewFrame, contents: previewImage)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownPoint = nil
    }

    func draggingSession(
        _ session: NSDraggingSession,
        willBeginAt screenPoint: NSPoint
    ) {
        let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        session.draggingPasteboard.addTypes([filenamesType], owner: nil)
        session.draggingPasteboard.setPropertyList([bundleURL.path], forType: filenamesType)
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        switch context {
        case .outsideApplication:
            return [.copy, .link, .generic]
        case .withinApplication:
            return .copy
        @unknown default:
            return .copy
        }
    }

    private func setupUI(title: String, subtitle: String) {
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderWidth = 1.5
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor

        iconView.image = appIcon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        badgeLabel.font = .systemFont(ofSize: 11, weight: .medium)
        badgeLabel.textColor = .controlAccentColor
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.stringValue = subtitle
        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSStackView(views: [titleLabel, badgeLabel])
        topRow.orientation = .horizontal
        topRow.spacing = 6
        topRow.alignment = .firstBaseline

        let textStack = NSStackView(views: [topRow, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 3
        textStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(textStack)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 44),
            iconView.heightAnchor.constraint(equalToConstant: 44),

            textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
}
