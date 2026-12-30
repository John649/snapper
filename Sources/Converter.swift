import AVFoundation
import AppKit

enum RecordingFormat: String {
    case mp4, gif, mp3
    var title: String { rawValue.uppercased() }

    /// What a new recording can be saved as.
    static let forRecording: [RecordingFormat] = [.mp4, .gif]
}

struct SnapperError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Turns a finished recording into another format with ffmpeg. The original is only read.
enum Converter {
    /// The copy inside the app. Tests point this at their own.
    static var tool = Bundle.main.url(forAuxiliaryExecutable: "ffmpeg")

    private static let gifPicture = "fps=15,scale='min(960,iw)':'min(960,ih)':force_original_aspect_ratio=decrease:flags=lanczos"

    /// `progress` goes from 0 to 1. Cancelling the task stops ffmpeg.
    static func convert(_ source: URL, to format: RecordingFormat, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        let target = temporaryFile(format.rawValue)
        let asset = AVURLAsset(url: source)
        let isGIF = source.pathExtension.lowercased() == "gif"
        let seconds = isGIF ? 0 : ((try? await asset.load(.duration))?.seconds ?? 0)
        func run(_ arguments: [String]) async throws { try await Converter.run(arguments, seconds: seconds, progress) }
        do {
            switch format {
            case .gif:
                // Picking the colours first, in a pass of its own, keeps memory low for long recordings.
                let colours = temporaryFile("png")
                defer { try? FileManager.default.removeItem(at: colours) }
                try await run(["-i", source.path, "-vf", "\(gifPicture),palettegen=stats_mode=diff", "-update", "1", colours.path])
                try await run(["-i", source.path, "-i", colours.path, "-lavfi",
                               "\(gifPicture)[picture];[picture][1:v]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle", target.path])
            case .mp4:
                try await run(["-i", source.path, "-vf", "crop=trunc(iw/2)*2:trunc(ih/2)*2", "-c:v", "libx264", "-preset", "veryfast",
                               "-crf", "18", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", target.path])
            case .mp3:
                let sound = isGIF ? [] : try await asset.loadTracks(withMediaType: .audio)
                guard !sound.isEmpty else { throw SnapperError("This recording has no sound.") }
                try await run(["-i", source.path, "-vn", "-c:a", "libmp3lame", "-q:a", "2", target.path])
            }
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        return target
    }

    private static func run(_ arguments: [String], seconds: Double, _ progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let tool else { throw SnapperError("The converter is missing from the app.") }
        try Task.checkCancellation()
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = tool
        process.arguments = ["-nostdin", "-v", "error", "-y", "-progress", "pipe:1"] + arguments
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { handle in
            for line in String(decoding: handle.availableData, as: UTF8.self).split(separator: "\n") where seconds > 0 {
                guard line.hasPrefix("out_time_us="), let done = Double(line.dropFirst(12)) else { continue }
                progress(min(1, max(0, done / 1_000_000 / seconds)))
            }
        }
        defer { output.fileHandleForReading.readabilityHandler = nil }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (finished: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in finished.resume() }
                do { try process.run() } catch {
                    process.terminationHandler = nil
                    finished.resume(throwing: error)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errors.fileHandleForReading.availableData, as: UTF8.self)
            throw SnapperError(message.split(separator: "\n").last.map(String.init) ?? "The conversion stopped early.")
        }
    }
}

/// Runs conversions one at a time and shows a small pill while they run.
@MainActor
final class Conversions {
    private struct Job { let source: URL; let format: RecordingFormat; let done: (Result<URL, Error>) -> Void }

    private var waiting: [Job] = []
    private var running: Task<Void, Never>?
    private let pill = ProgressPill()
    var onIdle: () -> Void = {}

    var isBusy: Bool { running != nil }

    func add(_ source: URL, to format: RecordingFormat, done: @escaping (Result<URL, Error>) -> Void) {
        waiting.append(Job(source: source, format: format, done: done))
        if running == nil { next() }
    }

    func cancelAll() {
        let dropped = waiting
        waiting = []
        dropped.forEach { $0.done(.failure(CancellationError())) }
        running?.cancel()
    }

    private func next() {
        guard !waiting.isEmpty else {
            running = nil
            pill.close()
            onIdle()
            return
        }
        let job = waiting.removeFirst(), title = "Making \(job.format.title)"
        pill.show(title) { [weak self] in self?.cancelAll() }
        running = Task {
            let result: Result<URL, Error>
            do {
                result = .success(try await Converter.convert(job.source, to: job.format) { [pill] value in
                    Task { @MainActor in pill.update("\(title) \(Int(value * 100))%") }
                })
            } catch {
                result = .failure(Task.isCancelled ? CancellationError() : error)
            }
            job.done(result)
            next()
        }
    }
}

@MainActor
final class ProgressPill {
    private var panel: OverlayPanel?
    private let label = NSTextField(labelWithString: "")

    func show(_ text: String, onCancel: @escaping () -> Void) {
        close()
        label.stringValue = text
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        label.textColor = .white
        let cancel = PillButton("Cancel", fill: NSColor(white: 0.35, alpha: 1), text: .white, onPress: onCancel)
        let row = NSStackView.darkPill([label, cancel])
        label.widthAnchor.constraint(greaterThanOrEqualToConstant: 125).isActive = true
        let area = NSScreen.underMouse.visibleFrame, width = row.fittingSize.width
        let panel = OverlayPanel(frame: CGRect(x: area.maxX - width - 20, y: area.minY + 20, width: width, height: 40), level: .statusBar)
        panel.contentView = row
        panel.hasShadow = true
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func update(_ text: String) { label.stringValue = text }

    func close() {
        panel?.close()
        panel = nil
    }
}
