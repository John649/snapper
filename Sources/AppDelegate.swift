import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let home = FileManager.default.homeDirectoryForCurrentUser
    private lazy var library = Library(ownFolder: home.appendingPathComponent("Pictures/Snapper"),
                                       desktop: home.appendingPathComponent("Desktop"))
    private lazy var actions = CaptureActions(
        copy: Clipboard.copy, open: open, reveal: reveal, trash: trash, convert: convert, showFrames: showFrames)
    private lazy var history = HistoryWindow(library: library, actions: actions)
    private lazy var previews = PreviewStack(actions: actions) { [unowned self] in history.show() }
    private let conversions = Conversions()
    private var viewers: [FrameViewer] = []
    private let screenshotter = Screenshotter()
    private let recorder = Recorder()
    private let picker = AreaPicker()
    private let hotKeys = HotKeys()
    private var status: NSStatusItem!
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let folder = SelfCheck.requestedFolder {
            SelfCheck.run(in: folder)
            return
        }
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.menu = NSMenu()
        status.menu?.delegate = self
        updateIcon()
        NSApp.mainMenu = makeMainMenu()

        library.onChange = { [unowned self] in if history.window.isVisible { history.reload() } }
        library.onNew = { [unowned self] in announce($0, own: $1) }
        library.start()
        recorder.onStateChange = { [unowned self] in updateIcon() }
        recorder.onFinish = { [unowned self] in recordingFinished($0) }
        conversions.onIdle = { [unowned self] in if quitting { NSApp.reply(toApplicationShouldTerminate: true) } }
        registerHotKeys()
    }

    /// Opening the app again, for example from Spotlight, shows the past captures.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        history.show()
        return false
    }

    /// Finishes a running recording first, so quitting never loses it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard status != nil, recorder.state == .recording || conversions.isBusy else { return .terminateNow }
        quitting = true
        if recorder.state == .recording { recorder.stop() }
        conversions.cancelAll()
        return .terminateLater
    }

    // MARK: Actions

    private func captureArea() {
        guard hasPermission() else { return }
        screenshotter.captureArea { [unowned self] in save($0, named: Capture.name(recording: false)) }
    }

    private func captureScreen() {
        guard hasPermission() else { return }
        screenshotter.captureScreen(.underMouse) { [unowned self] in save($0, named: Capture.name(recording: false)) }
    }

    private func toggleRecording() {
        if recorder.state != .idle { return recorder.stop() }
        if picker.isOpen { return picker.cancel() }
        guard hasPermission() else { return }
        picker.pick { [unowned self] choice in
            guard let (screen, area) = choice else { return }
            recorder.start(screen: screen, area: area, sound: Settings.recordSound)
        }
    }

    private func recordEntireScreen() {
        guard recorder.state == .idle, hasPermission() else { return }
        let screen = NSScreen.underMouse
        recorder.start(screen: screen, area: CGRect(origin: .zero, size: screen.frame.size), sound: Settings.recordSound)
    }

    private func recordingFinished(_ result: Result<URL, Error>) {
        let name = Capture.name(recording: true)
        switch result {
        case .success(let file) where Settings.recordingFormat == .gif && !quitting: saveAsGIF(file, named: name)
        case .success(let file): save(file, named: name)
        case .failure(let error): report("The recording didn't work", error)
        }
        if quitting, !conversions.isBusy { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    /// Recordings are always made as MP4 first. If the GIF fails or is cancelled, the MP4 is kept.
    private func saveAsGIF(_ file: URL, named name: String) {
        conversions.add(file, to: .gif) { [unowned self] result in
            switch result {
            case .success(let gif):
                save(gif, named: name)
                try? FileManager.default.removeItem(at: file)
            case .failure(let error):
                save(file, named: name)
                reportConversion(error, .gif)
            }
        }
    }

    private func convert(_ captures: [Capture], to format: RecordingFormat) {
        for capture in captures {
            conversions.add(capture.url, to: format) { [unowned self] result in
                switch result {
                case .success(let file): save(file, named: capture.url.deletingPathExtension().lastPathComponent)
                case .failure(let error): reportConversion(error, format)
                }
            }
        }
    }

    private func reportConversion(_ error: Error, _ format: RecordingFormat) {
        if !(error is CancellationError) { report("The \(format.title) couldn't be made", error) }
    }

    private func showFrames(_ capture: Capture) {
        Task {
            do {
                let frames = try await VideoFrames.load(capture.url), first = try await frames.picture(0)
                let viewer = FrameViewer(frames: frames, size: CGSize(width: first.width, height: first.height), save: { [unowned self] image, name in
                    saveFrame(image, named: name)
                }, report: { [unowned self] in report("That frame couldn't be read", $0) })
                viewer.onClose = { [unowned self, unowned viewer] in viewers.removeAll { $0 === viewer } }
                viewers.append(viewer)
                viewer.show()
            } catch { report("The video couldn't be opened", error) }
        }
    }

    private func saveFrame(_ image: CGImage, named name: String) {
        let file = temporaryFile("png")
        do {
            try image.png?.write(to: file)
            save(file, named: name)
        } catch { report("The frame couldn't be saved", error) }
    }

    private func save(_ file: URL, named name: String) {
        do { try library.add(file, named: name) } catch { report("The capture couldn't be saved", error) }
    }

    /// Every new capture is copied and previewed, whether Snapper or macOS took it.
    private func announce(_ capture: Capture, own: Bool) {
        guard own || Settings.previewMacScreenshots else { return }
        Clipboard.copy([capture])
        previews.show(capture, copied: true)
    }

    private func open(_ captures: [Capture]) { captures.forEach { NSWorkspace.shared.open($0.url) } }
    private func reveal(_ captures: [Capture]) { NSWorkspace.shared.activateFileViewerSelecting(captures.map(\.url)) }

    private func trash(_ captures: [Capture]) {
        library.trash(captures) { [unowned self] error in
            if let error { report("It couldn't be moved to the Trash", error) }
        }
    }

    // MARK: Permission

    private func hasPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        askForPermission()
        return false
    }

    /// The first request adds Snapper to the list in System Settings, so it only needs switching on there.
    private func askForPermission() {
        CGRequestScreenCaptureAccess()
        openPrivacySettings("Privacy_ScreenCapture")
    }

    private func openPrivacySettings(_ section: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(section)")!)
    }

    private func report(_ title: String, _ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }

    // MARK: Menus and shortcuts

    private func registerHotKeys() {
        let taken = [
            ("⌥⇧4", hotKeys.add(keyCode: 21) { [unowned self] in captureArea() }),
            ("⌥⇧3", hotKeys.add(keyCode: 20) { [unowned self] in captureScreen() }),
            ("⌥⇧5", hotKeys.add(keyCode: 23) { [unowned self] in toggleRecording() }),
            ("⌥⇧6", hotKeys.add(keyCode: 22) { [unowned self] in history.show() }),
        ].filter { !$0.1 }.map(\.0)
        if !taken.isEmpty { NSLog("Snapper: another app already uses \(taken.joined(separator: ", "))") }
    }

    private func updateIcon() {
        let recording = recorder.state != .idle
        let image = NSImage(systemSymbolName: recording ? "record.circle.fill" : "camera.viewfinder", accessibilityDescription: "Snapper")
        status.button?.image = recording ? image?.withSymbolConfiguration(.init(paletteColors: [.systemRed])) : image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let keys: NSEvent.ModifierFlags = [.option, .shift]
        menu.removeAllItems()
        if !CGPreflightScreenCaptureAccess() {
            menu.addItem(ActionItem("Allow Screen Recording…") { [unowned self] in askForPermission() })
        }
        if library.desktopDenied {
            menu.addItem(ActionItem("Allow Desktop Access…") { [unowned self] in openPrivacySettings("Privacy_FilesAndFolders") })
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        menu.addItem(ActionItem("Capture Area", key: "4", modifiers: keys) { [unowned self] in captureArea() })
        menu.addItem(ActionItem("Capture Whole Screen", key: "3", modifiers: keys) { [unowned self] in captureScreen() })
        let idle = recorder.state == .idle
        menu.addItem(ActionItem(idle ? "Record Area or Screen…" : "Stop Recording", key: "5", modifiers: keys) { [unowned self] in toggleRecording() })
        if idle { menu.addItem(ActionItem("Record Entire Screen") { [unowned self] in recordEntireScreen() }) }
        menu.addItem(ActionItem("Past Captures", key: "6", modifiers: keys) { [unowned self] in history.show() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Preview ⌘⇧4 Screenshots Too", checked: Settings.previewMacScreenshots) {
            Settings.previewMacScreenshots.toggle()
        })
        let formats = NSMenu()
        for format in RecordingFormat.forRecording {
            formats.addItem(ActionItem(format.title, checked: Settings.recordingFormat == format) { Settings.recordingFormat = format })
        }
        menu.addItem(withTitle: "Save Recordings As", action: nil, keyEquivalent: "").submenu = formats
        menu.addItem(ActionItem("Record Computer Sound", checked: Settings.recordSound) { Settings.recordSound.toggle() })
        menu.addItem(ActionItem("Open at Login", checked: SMAppService.mainApp.status == .enabled) { [unowned self] in toggleLogin() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Quit Snapper") { NSApp.terminate(nil) })
    }

    private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            report("Open at Login couldn't be changed", error)
        }
    }

    /// Never visible for a menu bar app, but it makes Cmd + C, A and W work in the history window.
    private func makeMainMenu() -> NSMenu {
        let edit = NSMenu()
        edit.addItem(withTitle: "Copy", action: #selector(CaptureGrid.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Select All", action: #selector(NSResponder.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let main = NSMenu()
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        return main
    }
}
