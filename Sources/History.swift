import AppKit

/// The window with every past capture, newest first, grouped by day.
final class HistoryWindow: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    private struct Day { let title: String; let captures: [Capture] }

    let window: NSWindow
    private let library: Library
    private let actions: CaptureActions
    private let grid = CaptureGrid()
    private let kinds = NSSegmentedControl(labels: ["All", "Screenshots", "Recordings"], trackingMode: .selectOne, target: nil, action: nil)
    private let count = NSTextField(labelWithString: "")
    private let empty = NSTextField(labelWithString: "Nothing here yet. Press ⌥⇧4 to take a screenshot.")
    private let more = NSPopUpButton(frame: .zero, pullsDown: true)
    private var buttons: [NSButton] = []
    private var days: [Day] = []

    init(library: Library, actions: CaptureActions) {
        self.library = library
        self.actions = actions
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Past captures"
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 640, height: 400)
        window.center()
        window.setFrameAutosaveName("History")
        buildGrid()
        buildLayout()
        reload()
    }

    func show() {
        reload()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(grid)
    }

    // MARK: Data

    func reload() {
        let selected = Set(selection)
        let shown = library.captures.filter { capture in
            kinds.selectedSegment == 0 || capture.isRecording == (kinds.selectedSegment == 2)
        }
        days = Self.byDay(shown)
        count.stringValue = "\(shown.count.formatted()) \(shown.count == 1 ? "capture" : "captures")"
        empty.isHidden = !shown.isEmpty
        grid.reloadData()
        grid.selectionIndexPaths = Set(days.enumerated().flatMap { section, day in
            day.captures.enumerated().filter { selected.contains($0.element) }.map { IndexPath(item: $0.offset, section: section) }
        })
        updateButtons()
    }

    private static func byDay(_ captures: [Capture]) -> [Day] {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        formatter.doesRelativeDateFormatting = true
        var days: [Day] = []
        var start = 0
        while start < captures.count {
            let date = captures[start].date
            let end = captures[start...].firstIndex { !calendar.isDate($0.date, inSameDayAs: date) } ?? captures.count
            days.append(Day(title: formatter.string(from: date), captures: Array(captures[start..<end])))
            start = end
        }
        return days
    }

    private func capture(at path: IndexPath) -> Capture { days[path.section].captures[path.item] }
    private var selection: [Capture] { grid.selectionIndexPaths.sorted().map(capture) }

    // MARK: Layout

    private func buildGrid() {
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = CGSize(width: 220, height: 164)
        layout.minimumInteritemSpacing = 14
        layout.minimumLineSpacing = 14
        layout.sectionInset = NSEdgeInsets(top: 4, left: 20, bottom: 20, right: 20)
        layout.headerReferenceSize = CGSize(width: 0, height: 34)
        grid.collectionViewLayout = layout
        grid.register(CaptureCell.self, forItemWithIdentifier: CaptureCell.identifier)
        grid.register(DayHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                      withIdentifier: DayHeader.identifier)
        grid.dataSource = self
        grid.delegate = self
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        // Copy only, so dropping a capture in Finder never moves the original.
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.setDraggingSourceOperationMask([], forLocal: true)
        grid.onOpen = { [unowned self] in actions.open(selection) }
        grid.onCopy = { [unowned self] in actions.copy(selection) }
        grid.onDelete = { [unowned self] in confirmTrash() }
        grid.makeMenu = { [unowned self] in makeMenu() }
    }

    private func buildLayout() {
        kinds.selectedSegment = 0
        kinds.target = self
        kinds.action = #selector(changeKind)
        count.textColor = .secondaryLabelColor
        empty.textColor = .secondaryLabelColor
        buttons = [("Copy", #selector(copySelection)), ("Open", #selector(openSelection)), ("Move to Trash", #selector(confirmTrash))]
            .map { NSButton(title: $0, target: self, action: $1) }
        more.addItem(withTitle: "Recording")
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [kinds, count, spacer, more] + buttons)
        bar.spacing = 10
        bar.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)

        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        let content = NSView()
        for view in [bar, scroll, empty] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
        window.contentView = content
    }

    private func makeMenu() -> NSMenu { actions.menu(for: selection) { [unowned self] in confirmTrash() } }

    private func updateButtons() {
        let any = !grid.selectionIndexPaths.isEmpty
        buttons.forEach { $0.isEnabled = any }
        let items = actions.recordingItems(for: selection)
        while more.numberOfItems > 1 { more.removeItem(at: 1) }
        items.forEach { more.menu?.addItem($0) }
        more.isEnabled = !items.isEmpty
    }

    @objc private func changeKind() { reload() }
    @objc private func copySelection() { actions.copy(selection) }
    @objc private func openSelection() { actions.open(selection) }

    /// One file goes straight to the Trash. Several ask first.
    @objc private func confirmTrash() {
        let chosen = selection
        guard chosen.count > 1 else {
            if !chosen.isEmpty { actions.trash(chosen) }
            return
        }
        let alert = NSAlert()
        alert.messageText = "Move \(chosen.count) captures to the Trash?"
        alert.informativeText = "You can put them back from the Trash."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [actions] answer in
            if answer == .alertFirstButtonReturn { actions.trash(chosen) }
        }
    }

    // MARK: Collection view

    func numberOfSections(in collectionView: NSCollectionView) -> Int { days.count }
    func collectionView(_ view: NSCollectionView, numberOfItemsInSection section: Int) -> Int { days[section].captures.count }

    func collectionView(_ view: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let cell = view.makeItem(withIdentifier: CaptureCell.identifier, for: path) as! CaptureCell
        cell.show(capture(at: path))
        return cell
    }

    func collectionView(_ view: NSCollectionView, viewForSupplementaryElementOfKind kind: String, at path: IndexPath) -> NSView {
        let header = view.makeSupplementaryView(ofKind: kind, withIdentifier: DayHeader.identifier, for: path) as! DayHeader
        header.label.stringValue = days[path.section].title
        return header
    }

    func collectionView(_ view: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { updateButtons() }
    func collectionView(_ view: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { updateButtons() }

    func collectionView(_ view: NSCollectionView, pasteboardWriterForItemAt path: IndexPath) -> NSPasteboardWriting? {
        capture(at: path).url as NSURL
    }
}

/// Adds double-click, Return, Delete, Cmd + C and a right-click menu.
final class CaptureGrid: NSCollectionView {
    var onOpen: () -> Void = {}
    var onCopy: () -> Void = {}
    var onDelete: () -> Void = {}
    var makeMenu: () -> NSMenu? = { nil }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.clickCount == 2, item(under: event) != nil { onOpen() }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onOpen()
        case 51, 117: onDelete()
        default: super.keyDown(with: event)
        }
    }

    @objc func copy(_ sender: Any?) { onCopy() }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let path = item(under: event) else { return nil }
        if !selectionIndexPaths.contains(path) {
            selectionIndexPaths = [path]
            delegate?.collectionView?(self, didSelectItemsAt: [path])
        }
        return makeMenu()
    }

    private func item(under event: NSEvent) -> IndexPath? { indexPathForItem(at: convert(event.locationInWindow, from: nil)) }
}

final class DayHeader: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("DayHeader")
    let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
                                     label.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class CaptureCell: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("CaptureCell")
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter
    }()

    private let picture = CALayer()
    private let label = NSTextField(labelWithString: "")
    private var loading: Operation?
    private var shown: Capture?

    override func loadView() {
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 220, height: 164))
        root.wantsLayer = true
        picture.frame = CGRect(x: 0, y: 24, width: 220, height: 140)
        picture.contentsGravity = .resizeAspect
        picture.cornerRadius = 8
        picture.masksToBounds = true
        picture.backgroundColor = NSColor(white: 0.5, alpha: 0.18).cgColor
        root.layer?.addSublayer(picture)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.frame = CGRect(x: 0, y: 2, width: 220, height: 17)
        root.addSubview(label)
        view = root
    }

    func show(_ capture: Capture) {
        shown = capture
        view.toolTip = capture.url.lastPathComponent
        let time = Self.clock.string(from: capture.date)
        label.stringValue = capture.isRecording ? "▶ \(time)" : time
        loading = Thumbnails.shared.load(capture, pixels: 440) { [weak self] thumbnail in
            guard let self, shown == capture, let thumbnail else { return }
            setPicture(thumbnail.image)
            if let badge = thumbnail.badge { label.stringValue = "▶ \(badge)  ·  \(time)" }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel()
        shown = nil
        setPicture(nil)
    }

    override var isSelected: Bool {
        didSet {
            picture.borderWidth = isSelected ? 4 : 0
            picture.borderColor = NSColor.controlAccentColor.cgColor
        }
    }

    private func setPicture(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image
        CATransaction.commit()
    }
}
