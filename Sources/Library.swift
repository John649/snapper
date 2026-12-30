import AppKit

/// Every capture on this Mac, newest first. It only reads the Desktop folders;
/// new captures from Snapper go to its own folder.
final class Library {
    struct Folder {
        let url: URL
        /// The Desktop holds other files too, so only macOS capture names count there.
        let onlyCaptureNames: Bool
        let isOwn: Bool
    }

    let ownFolder: URL
    private(set) var captures: [Capture] = []
    private(set) var desktopDenied = false
    var onChange: () -> Void = {}
    /// A capture that was just saved, by Snapper (`true`) or by macOS (`false`).
    var onNew: (Capture, Bool) -> Void = { _, _ in }

    private let desktop: URL
    private let folders: [Folder]
    private var contents: [URL: [Capture]] = [:]
    private var watchers: [DispatchSourceFileSystemObject] = []

    init(ownFolder: URL, desktop: URL) {
        self.ownFolder = ownFolder
        self.desktop = desktop
        let sorted = desktop.appendingPathComponent("Screen Captures")
        folders = [
            Folder(url: ownFolder, onlyCaptureNames: false, isOwn: true),
            Folder(url: desktop, onlyCaptureNames: true, isOwn: false),
            Folder(url: sorted.appendingPathComponent("Screenshots"), onlyCaptureNames: false, isOwn: false),
            Folder(url: sorted.appendingPathComponent("Recordings"), onlyCaptureNames: false, isOwn: false),
        ]
    }

    /// The first look happens in the background, because macOS holds it up until the
    /// person has answered whether Snapper may read the Desktop.
    func start() {
        try? FileManager.default.createDirectory(at: ownFolder, withIntermediateDirectories: true)
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let found = folders.map(scan)
            let denied = (try? FileManager.default.contentsOfDirectory(atPath: desktop.path)) == nil
            DispatchQueue.main.async { [self] in
                desktopDenied = denied
                for (folder, captures) in zip(folders, found) { contents[folder.url] = captures }
                publish()
                for folder in folders {
                    watch(folder)
                    refresh(folder)
                }
            }
        }
    }

    /// Moves a finished file into Snapper's folder. The folder watcher then announces it.
    func add(_ temporaryFile: URL, named name: String) throws {
        let type = temporaryFile.pathExtension
        var target = ownFolder.appendingPathComponent("\(name).\(type)")
        var copy = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = ownFolder.appendingPathComponent("\(name) (\(copy)).\(type)")
            copy += 1
        }
        try FileManager.default.createDirectory(at: ownFolder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: temporaryFile, to: target)
    }

    /// Moves files to the Trash, where they can be put back.
    func trash(_ captures: [Capture], done: @escaping (Error?) -> Void = { _ in }) {
        NSWorkspace.shared.recycle(captures.map(\.url)) { _, error in
            DispatchQueue.main.async { done(error) }
        }
    }

    private func watch(_ folder: Folder) {
        let descriptor = open(folder.url.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in self?.refresh(folder) }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watchers.append(source)
    }

    private func refresh(_ folder: Folder) {
        let before = Set((contents[folder.url] ?? []).map(\.url))
        let now = scan(folder)
        guard Set(now.map(\.url)) != before else { return }
        contents[folder.url] = now
        publish()
        for capture in now.reversed() where !before.contains(capture.url) && isFresh(capture.url) {
            onNew(capture, folder.isOwn)
        }
    }

    /// Files put back from the Trash or moved in later are not new captures.
    private func isFresh(_ url: URL) -> Bool {
        let modified = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        return modified.map { Date().timeIntervalSince($0) < 60 } ?? false
    }

    private func scan(_ folder: Folder) -> [Capture] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder.url, includingPropertiesForKeys: [.creationDateKey], options: .skipsHiddenFiles)) ?? []
        return files.compactMap { url in
            guard Capture.kind(of: url) != nil else { return nil }
            if folder.onlyCaptureNames, !Self.isCaptureName(url.lastPathComponent) { return nil }
            let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
            return Capture(url: url, date: date ?? .distantPast)
        }.sorted { $0.date > $1.date }
    }

    static func isCaptureName(_ name: String) -> Bool {
        ["Screenshot ", "Screen Shot ", "Screen Recording "].contains { name.hasPrefix($0) }
    }

    private func publish() {
        captures = contents.values.joined().sorted { $0.date > $1.date }
        onChange()
    }
}
