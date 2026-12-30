import AppKit

/// A window that floats over everything on every Space without taking focus from the app in use.
class OverlayPanel: NSPanel {
    init(frame: CGRect, level: NSWindow.Level) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

extension NSStackView {
    /// The dark rounded bar used by the recording controls.
    static func darkPill(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 6)
        row.wantsLayer = true
        row.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.95).cgColor
        row.layer?.cornerRadius = 20
        return row
    }
}

/// A round-cornered button that works on the first click, even when another app is in front.
final class PillButton: NSButton {
    private let onPress: () -> Void
    private let fill: NSColor

    init(_ title: String, symbol: String? = nil, fill: NSColor = NSColor(white: 1, alpha: 0.95),
         text: NSColor = .black, onPress: @escaping () -> Void) {
        self.onPress = onPress
        self.fill = fill
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.backgroundColor = fill.cgColor
        contentTintColor = text
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: text])
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: title.isEmpty ? symbol : title)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .bold))
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
        target = self
        action = #selector(press)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return title.isEmpty ? NSSize(width: 26, height: 26) : NSSize(width: size.width + 24, height: 28)
    }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var isHighlighted: Bool {
        didSet { layer?.backgroundColor = (isHighlighted ? fill.blended(withFraction: 0.25, of: .gray) ?? fill : fill).cgColor }
    }

    @objc private func press() { onPress() }
}
