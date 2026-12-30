import AVFoundation
import AppKit
import ImageIO

struct Capture: Hashable {
    let url: URL
    let date: Date

    enum Kind { case picture, video, gif, sound }

    /// Nil for files that aren't captures at all.
    static func kind(of url: URL) -> Kind? {
        switch url.pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "heic", "tiff": .picture
        case "mov", "mp4", "m4v": .video
        case "gif": .gif
        case "mp3": .sound
        default: nil
        }
    }

    var kind: Kind { Self.kind(of: url) ?? .picture }
    var isRecording: Bool { kind != .picture }

    /// The other formats this can be saved as.
    var formats: [RecordingFormat] {
        switch kind {
        case .picture, .sound: []
        case .gif: [.mp4]
        case .video: url.pathExtension.lowercased() == "mp4" ? [.gif, .mp3] : [.gif, .mp4, .mp3]
        }
    }

    /// Same naming as macOS, so files sort and read the same way.
    static func name(recording: Bool, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let stamp = formatter.string(from: date)
        return "\(recording ? "Screen Recording" : "Screenshot") \(stamp)"
    }
}

enum Clipboard {
    /// Tests swap this for a private pasteboard.
    static var board = NSPasteboard.general

    /// One screenshot is copied as a picture, so it pastes into chats. Anything else is copied as files.
    static func copy(_ captures: [Capture]) {
        guard !captures.isEmpty else { return }
        board.clearContents()
        if captures.count == 1, !captures[0].isRecording, let picture = pictureItem(captures[0].url) {
            board.writeObjects([picture])
        } else {
            board.writeObjects(captures.map { $0.url as NSURL })
        }
    }

    static func copy(_ image: CGImage) {
        guard let png = image.png else { return }
        board.clearContents()
        board.setData(png, forType: .png)
    }

    private static func pictureItem(_ url: URL) -> NSPasteboardItem? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let isPNG = url.pathExtension.lowercased() == "png"
        guard let png = isPNG ? data : NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
        else { return nil }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        return item
    }
}

extension CGImage {
    var png: Data? { NSBitmapImageRep(cgImage: self).representation(using: .png, properties: [:]) }
}

struct Thumbnail {
    let image: CGImage
    /// The length of a recording, or that it is a GIF.
    let badge: String?
}

final class Thumbnails {
    static let shared = Thumbnails()

    private final class Entry { let value: Thumbnail; init(_ value: Thumbnail) { self.value = value } }
    private let cache = NSCache<NSString, Entry>()
    private let queue = OperationQueue()

    private init() {
        cache.countLimit = 400
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
    }

    /// Calls back on the main thread. The returned operation can be cancelled when a cell scrolls away.
    @discardableResult
    func load(_ capture: Capture, pixels: Int, done: @escaping (Thumbnail?) -> Void) -> Operation? {
        let key = "\(capture.url.path)|\(capture.date.timeIntervalSince1970)|\(pixels)" as NSString
        if let hit = cache.object(forKey: key) {
            done(hit.value)
            return nil
        }
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak operation, cache] in
            guard operation?.isCancelled == false else { return }
            let thumbnail = switch capture.kind {
            case .picture: Self.picture(capture.url, pixels, badge: nil)
            case .gif: Self.picture(capture.url, pixels, badge: "GIF")
            case .video: Self.video(capture.url, pixels)
            case .sound: Self.sound(capture.url)
            }
            if let thumbnail { cache.setObject(Entry(thumbnail), forKey: key) }
            DispatchQueue.main.async { if operation?.isCancelled != true { done(thumbnail) } }
        }
        queue.addOperation(operation)
        return operation
    }

    private static func picture(_ url: URL, _ pixels: Int, badge: String?) -> Thumbnail? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: pixels]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { Thumbnail(image: $0, badge: badge) }
    }

    private static func video(_ url: URL, _ pixels: Int) -> Thumbnail? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: pixels, height: pixels)
        return waitFor {
            guard let image = try? await generator.image(at: .zero).image else { return nil }
            return Thumbnail(image: image, badge: await length(asset))
        }
    }

    /// Sound has no picture, so it gets a waveform on a dark card.
    private static func sound(_ url: URL) -> Thumbnail? {
        let size = CGSize(width: 560, height: 300)
        let picture = NSImage(size: size, flipped: false) { area in
            NSColor(white: 0.16, alpha: 1).setFill()
            area.fill()
            let style = NSImage.SymbolConfiguration(pointSize: 110, weight: .medium).applying(.init(paletteColors: [.white]))
            guard let symbol = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?.withSymbolConfiguration(style) else { return false }
            symbol.draw(at: CGPoint(x: area.midX - symbol.size.width / 2, y: area.midY - symbol.size.height / 2), from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        guard let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return waitFor { Thumbnail(image: image, badge: "MP3  \(await length(AVURLAsset(url: url)))") }
    }

    private static func length(_ asset: AVURLAsset) async -> String {
        formatDuration(Int(((try? await asset.load(.duration))?.seconds ?? 0).rounded()))
    }

    /// Only used on the thumbnail queue, never on the main thread.
    private static func waitFor(_ make: @escaping () async -> Thumbnail?) -> Thumbnail? {
        let finished = DispatchSemaphore(value: 0)
        var result: Thumbnail?
        Task.detached {
            result = await make()
            finished.signal()
        }
        finished.wait()
        return result
    }
}

func formatDuration(_ seconds: Int) -> String {
    seconds >= 3600
        ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        : String(format: "%d:%02d", seconds / 60, seconds % 60)
}
