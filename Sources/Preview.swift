import AppKit

/// The previews in the bottom right corner, newest at the bottom.
final class PreviewStack {
    static let secondsVisible: TimeInterval = 10
    private static let maximum = 3
    private static let margin: CGFloat = 20
    private static let gap: CGFloat = 12

    private let actions: CaptureActions
    private let showHistory: () -> Void
    private(set) var panels: [OverlayPanel] = []
    private var area = CGRect.zero

    init(actions: CaptureActions, showHistory: @escaping () -> Void) {
        self.actions = actions
        self.showHistory = showHistory
    }

    func show(_ capture: Capture, copied: Bool, on visibleArea: CGRect = NSScreen.underMouse.visibleFrame) {
        Thumbnails.shared.load(capture, pixels: 640) { [weak self] thumbnail in
            guard let self, let thumbnail else { return }
            area = visibleArea
            let card = PreviewCard(capture: capture, thumbnail: thumbnail, copied: copied, actions: actions, showHistory: showHistory)
            let panel = OverlayPanel(frame: CGRect(origin: .zero, size: card.frame.size), level: .statusBar)
            panel.hasShadow = true
            panel.contentView = card
            card.onDismiss = { [weak self, weak panel] in panel.map { self?.dismiss($0) } }
            panels.insert(panel, at: 0)
            panels.dropFirst(Self.maximum).forEach(dismiss)

            let target = origins()[0]
            panel.setFrameOrigin(CGPoint(x: target.x + 40, y: target.y))
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            arrange()
            card.startTimer()
        }
    }

    func dismissAll() { panels.forEach(dismiss) }

    private func dismiss(_ panel: OverlayPanel) {
        guard let index = panels.firstIndex(of: panel) else { return }
        panels.remove(at: index)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
            panel.animator().setFrame(panel.frame.offsetBy(dx: 40, dy: 0), display: true)
        }, completionHandler: { panel.close() })
        arrange()
    }

    private func origins() -> [CGPoint] {
        var y = area.minY + Self.margin
        return panels.map { panel in
            defer { y += panel.frame.height + Self.gap }
            return CGPoint(x: area.maxX - Self.margin - panel.frame.width, y: y)
        }
    }

    private func arrange() {
        let targets = origins()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for (panel, target) in zip(panels, targets) {
                panel.animator().alphaValue = 1
                panel.animator().setFrame(CGRect(origin: target, size: panel.frame.size), display: true)
            }
        }
    }
}

/// One preview: drag it into another app, click it to open it, or use its buttons.
final class PreviewCard: NSView, NSDraggingSource {
    var onDismiss: () -> Void = {}

    private let capture: Capture
    private let picture: CGImage
    private let actions: CaptureActions
    private let showHistory: () -> Void
    private let shade = NSView()
    private let badge = NSTextField(labelWithString: "")
    private var controls: [NSView] = []
    private var timer: Timer?
    private var mouseDownPoint: CGPoint?
    private var swipe: CGFloat = 0

    init(capture: Capture, thumbnail: Thumbnail, copied: Bool, actions: CaptureActions, showHistory: @escaping () -> Void) {
        self.capture = capture
        self.picture = thumbnail.image
        self.actions = actions
        self.showHistory = showHistory
        super.init(frame: CGRect(origin: .zero, size: Self.size(for: thumbnail.image)))
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.35).cgColor
        layer?.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor
        layer?.contents = thumbnail.image
        layer?.contentsGravity = .resizeAspect

        shade.wantsLayer = true
        shade.layer?.backgroundColor = NSColor(white: 0, alpha: 0.5).cgColor
        shade.frame = bounds
        addSubview(shade)
        addControls()
        addBadge([copied ? "Copied" : nil, thumbnail.badge].compactMap { $0 }.joined(separator: "  "))
        setHovering(false)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    static func size(for image: CGImage) -> CGSize {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let scale = min(280 / width, 190 / height, 1)
        return CGSize(width: max(200, (width * scale).rounded()), height: max(110, (height * scale).rounded()))
    }

    func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: PreviewStack.secondsVisible, repeats: false) { [weak self] _ in self?.dismiss() }
    }

    func setHovering(_ hovering: Bool) {
        shade.isHidden = !hovering
        controls.forEach { $0.isHidden = !hovering }
        badge.superview?.isHidden = hovering || badge.stringValue.isEmpty
    }

    private func dismiss() {
        timer?.invalidate()
        onDismiss()
    }

    private func addControls() {
        let copy = PillButton("Copy") { [unowned self] in actions.copy([capture]); dismiss() }
        let open = PillButton("Open") { [unowned self] in actions.open([capture]); dismiss() }
        let more = PillButton("", symbol: "ellipsis") { [unowned self] in showMenu() }
        more.toolTip = "More"
        let main = NSStackView(views: [copy, open, more])
        main.spacing = 8
        let close = PillButton("", symbol: "xmark") { [unowned self] in dismiss() }
        close.toolTip = "Dismiss"
        let history = PillButton("", symbol: "square.grid.2x2.fill") { [unowned self] in showHistory(); dismiss() }
        history.toolTip = "Past captures"
        controls = [main, close, history]
        for control in controls {
            control.translatesAutoresizingMaskIntoConstraints = false
            addSubview(control)
        }
        NSLayoutConstraint.activate([
            main.centerXAnchor.constraint(equalTo: centerXAnchor),
            main.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            close.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            history.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            history.topAnchor.constraint(equalTo: topAnchor, constant: 8),
        ])
    }

    private func addBadge(_ text: String) {
        badge.stringValue = text
        badge.font = .systemFont(ofSize: 11, weight: .semibold)
        badge.textColor = .white
        badge.sizeToFit()
        let back = NSView(frame: CGRect(x: 8, y: 8, width: badge.frame.width + 14, height: 20))
        back.wantsLayer = true
        back.layer?.backgroundColor = NSColor(white: 0, alpha: 0.7).cgColor
        back.layer?.cornerRadius = 10
        badge.setFrameOrigin(CGPoint(x: 7, y: (20 - badge.frame.height) / 2))
        back.addSubview(badge)
        addSubview(back)
    }

    // MARK: Mouse

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        timer?.invalidate()
        setHovering(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovering(false)
        startTimer()
    }

    override func mouseDown(with event: NSEvent) { mouseDownPoint = event.locationInWindow }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4 else { return }
        mouseDownPoint = nil
        timer?.invalidate()
        let item = NSDraggingItem(pasteboardWriter: capture.url as NSURL)
        item.setDraggingFrame(bounds, contents: NSImage(cgImage: picture, size: bounds.size))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseDownPoint != nil else { return }
        mouseDownPoint = nil
        actions.open([capture])
        dismiss()
    }

    /// Two-finger swipe to the right dismisses it, like the macOS preview.
    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return }
        if event.phase == .began { swipe = 0 }
        swipe += event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        if swipe > 40 { swipe = 0; dismiss() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        actions.menu(for: [capture]) { [unowned self] in actions.trash([capture]); dismiss() }
    }

    private func showMenu() {
        guard let event = NSApp.currentEvent, let menu = menu(for: event) else { return }
        timer?.invalidate()
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        startTimer()
    }

    // MARK: Dragging out

    /// Copy only, so dropping it in Finder never moves the original.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation.isEmpty { startTimer() } else { dismiss() }
    }
}
