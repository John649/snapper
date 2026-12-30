import AppKit

/// Dims every display and lets the person drag out the area to record.
/// A click without dragging picks that whole display.
final class AreaPicker {
    private var panels: [OverlayPanel] = []
    private var done: ((NSScreen, CGRect)?) -> Void = { _ in }

    var isOpen: Bool { !panels.isEmpty }

    /// The area is in the display's own points, with (0, 0) at its bottom left.
    func pick(_ done: @escaping ((NSScreen, CGRect)?) -> Void) {
        guard !isOpen else { return }
        self.done = done
        for screen in NSScreen.screens {
            let panel = PickerPanel(frame: screen.frame, level: .screenSaver)
            let view = PickerView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.onPick = { [weak self] area in self?.finish(area.map { (screen, $0) }) }
            if screen == .underMouse { view.addBar() }
            panel.contentView = view
            panel.orderFrontRegardless()
            panels.append(panel)
            if screen == .underMouse {
                panel.makeKey()
                panel.makeFirstResponder(view)
            }
        }
    }

    func cancel() { finish(nil) }

    private func finish(_ result: (NSScreen, CGRect)?) {
        guard isOpen else { return }
        panels.forEach { $0.close() }
        panels = []
        done(result)
    }

    private final class PickerPanel: OverlayPanel {
        override var canBecomeKey: Bool { true }
    }
}

final class PickerView: NSView {
    var onPick: (CGRect?) -> Void = { _ in }
    private var start: CGPoint?
    private var selection = CGRect.zero
    private var bar: NSView?

    static let smallest: CGFloat = 16

    /// Entire screen, the format, and Cancel. Dragging anywhere else picks an area.
    func addBar() {
        let hint = NSTextField(labelWithString: "Drag to record an area, or")
        hint.font = .systemFont(ofSize: 13, weight: .semibold)
        hint.textColor = .white
        let screen = PillButton("Record Entire Screen", fill: .systemRed, text: .white) { [unowned self] in onPick(bounds) }
        let formats = NSSegmentedControl(labels: RecordingFormat.forRecording.map(\.title), trackingMode: .selectOne, target: self, action: #selector(changeFormat))
        formats.selectedSegment = RecordingFormat.forRecording.firstIndex(of: Settings.recordingFormat) ?? 0
        formats.appearance = NSAppearance(named: .darkAqua)
        formats.refusesFirstResponder = true
        let cancel = PillButton("", symbol: "xmark", fill: NSColor(white: 0.35, alpha: 1), text: .white) { [unowned self] in onPick(nil) }
        cancel.toolTip = "Cancel (Esc)"
        let bar = NSStackView.darkPill([hint, screen, formats, cancel])
        bar.edgeInsets.right = 8
        bar.layer?.cornerRadius = 22
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([bar.heightAnchor.constraint(equalToConstant: 44),
                                     bar.centerXAnchor.constraint(equalTo: centerXAnchor),
                                     bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -120)])
        self.bar = bar
    }

    @objc private func changeFormat(_ sender: NSSegmentedControl) {
        Settings.recordingFormat = RecordingFormat.forRecording[sender.selectedSegment]
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cancelOperation(_ sender: Any?) { onPick(nil) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onPick(nil) } else { super.keyDown(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) { onPick(nil) }
    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                           width: abs(point.x - start.x), height: abs(point.y - start.y)).intersection(bounds)
        bar?.isHidden = true
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        let dragged = max(selection.width, selection.height) > 4
        let bigEnough = min(selection.width, selection.height) >= Self.smallest
        start = nil
        if !dragged {
            onPick(bounds)
        } else if bigEnough {
            onPick(selection.integral)
        } else {
            selection = .zero
            bar?.isHidden = false
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0, alpha: 0.35).setFill()
        bounds.fill()
        if selection.isEmpty {
            if bar == nil { label("Drag to record an area here, or click for this whole screen", at: CGPoint(x: bounds.midX, y: bounds.midY)) }
        } else {
            // Nearly clear instead of fully clear, so clicks still land on this window.
            NSColor(white: 0, alpha: 0.01).setFill()
            selection.fill(using: .copy)
            NSColor.white.setStroke()
            NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5)).stroke()
            label("\(Int(selection.width)) × \(Int(selection.height))",
                  at: CGPoint(x: selection.midX, y: max(selection.minY - 22, 20)))
        }
    }

    private func label(_ text: String, at center: CGPoint) {
        let string = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.white])
        let size = string.size()
        let box = CGRect(x: center.x - size.width / 2 - 12, y: center.y - size.height / 2 - 6,
                         width: size.width + 24, height: size.height + 12)
        NSColor(white: 0, alpha: 0.8).setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        string.draw(at: CGPoint(x: box.minX + 12, y: box.minY + 6))
    }
}
