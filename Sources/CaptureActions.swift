import AppKit

/// What can be done with captures, shared by the preview and the past captures window.
struct CaptureActions {
    var copy: ([Capture]) -> Void = { _ in }
    var open: ([Capture]) -> Void = { _ in }
    var reveal: ([Capture]) -> Void = { _ in }
    var trash: ([Capture]) -> Void = { _ in }
    var convert: ([Capture], RecordingFormat) -> Void = { _, _ in }
    var showFrames: (Capture) -> Void = { _ in }

    func menu(for captures: [Capture], onTrash: (() -> Void)? = nil) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionItem("Copy") { copy(captures) })
        menu.addItem(ActionItem("Open") { open(captures) })
        menu.addItem(ActionItem("Show in Finder") { reveal(captures) })
        let more = recordingItems(for: captures)
        if !more.isEmpty { menu.addItem(.separator()) }
        more.forEach(menu.addItem)
        menu.addItem(.separator())
        menu.addItem(ActionItem("Move to Trash") { if let onTrash { onTrash() } else { trash(captures) } })
        return menu
    }

    /// Frame by Frame and the formats every one of these captures can be saved as.
    func recordingItems(for captures: [Capture]) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if captures.count == 1, captures[0].kind == .video {
            items.append(ActionItem("Frame by Frame") { showFrames(captures[0]) })
        }
        for format in [RecordingFormat.gif, .mp4, .mp3] where !captures.isEmpty && captures.allSatisfy({ $0.formats.contains(format) }) {
            items.append(ActionItem(format == .mp3 ? "Save Sound as MP3" : "Save as \(format.title)") { convert(captures, format) })
        }
        return items
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [], checked: Bool = false, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        state = checked ? .on : .off
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run() }
}
