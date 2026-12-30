import AppKit
import ScreenCaptureKit

/// Records one area of one display to an H.264 .mp4, with the computer's sound.
@MainActor
final class Recorder: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    enum State { case idle, starting, recording, stopping }

    private(set) var state = State.idle { didSet { onStateChange() } }
    var onStateChange: () -> Void = {}
    var onFinish: (Result<URL, Error>) -> Void = { _ in }

    private var stream: SCStream?
    private var file: URL?
    private var frame: RecordingFrame?

    /// `area` is in the display's own points, with (0, 0) at its bottom left.
    func start(screen: NSScreen, area: CGRect, sound: Bool) {
        guard state == .idle else { return }
        state = .starting
        let frame = RecordingFrame(screen: screen, area: area) { [weak self] in self?.stop() }
        self.frame = frame
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
                    throw CocoaError(.featureUnsupported)
                }
                // Snapper's own windows (the outline, the Stop button, previews) stay out of the video.
                let own = content.applications.filter { $0.processID == getpid() }
                let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                let file = temporaryFile("mp4")
                let output = SCRecordingOutputConfiguration()
                output.outputURL = file
                output.outputFileType = .mp4
                output.videoCodecType = .h264
                let stream = SCStream(filter: filter, configuration: Self.configuration(screen, area, sound), delegate: self)
                try stream.addRecordingOutput(SCRecordingOutput(configuration: output, delegate: self))
                self.file = file
                self.stream = stream
                try await stream.startCapture()
            } catch {
                finish(.failure(error))
            }
        }
    }

    func stop() {
        guard state == .recording, let stream else { return }
        state = .stopping
        Task {
            do { try await stream.stopCapture() } catch { finish(.failure(error)) }
        }
    }

    static func configuration(_ screen: NSScreen, _ area: CGRect, _ sound: Bool) -> SCStreamConfiguration {
        let size = pixelSize(area.size, scale: screen.backingScaleFactor)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = CGRect(x: area.minX, y: screen.frame.height - area.maxY, width: area.width, height: area.height)
        configuration.width = size.width
        configuration.height = size.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.showsCursor = true
        configuration.capturesAudio = sound
        configuration.excludesCurrentProcessAudio = true
        return configuration
    }

    /// H.264 needs even sizes and tops out at 4096 pixels across.
    nonisolated static func pixelSize(_ size: CGSize, scale: CGFloat) -> (width: Int, height: Int) {
        let fit = min(scale, 4096 / max(size.width, size.height))
        func even(_ length: CGFloat) -> Int { max(2, Int(length * fit) / 2 * 2) }
        return (even(size.width), even(size.height))
    }

    private func finish(_ result: Result<URL, Error>) {
        guard state != .idle else { return }
        frame?.close()
        frame = nil
        stream = nil
        file = nil
        state = .idle
        onFinish(result)
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard self.state == .starting else { return }
            self.state = .recording
            self.frame?.startClock()
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            if let file = self.file { self.finish(.success(file)) }
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in self.finish(.failure(error)) }
    }

    /// Also called when the recording is stopped from the macOS menu bar. The file is still
    /// finished in that case, so give that a moment before calling it a failure.
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if self.stream === stream { self.finish(.failure(error)) }
        }
    }
}

/// The outline around the recorded area and the pill with the time and Stop button.
@MainActor
final class RecordingFrame {
    private let outline: OverlayPanel
    private let pill: OverlayPanel
    private let time = NSTextField(labelWithString: "Starting")
    private var timer: Timer?

    init(screen: NSScreen, area: CGRect, onStop: @escaping () -> Void) {
        let global = area.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        outline = OverlayPanel(frame: global.insetBy(dx: -3, dy: -3), level: .statusBar)
        outline.ignoresMouseEvents = true
        let border = NSView()
        border.wantsLayer = true
        border.layer?.borderWidth = 3
        border.layer?.borderColor = NSColor.systemRed.cgColor
        outline.contentView = border

        time.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        time.textColor = .white
        time.alignment = .center
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        dot.layer?.cornerRadius = 5
        let stop = PillButton("Stop", fill: .systemRed, text: .white, onPress: onStop)
        let row = NSStackView.darkPill([dot, time, stop])
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 10), dot.heightAnchor.constraint(equalToConstant: 10),
            time.widthAnchor.constraint(equalToConstant: 60)])

        let size = CGSize(width: row.fittingSize.width, height: 40)
        // Under the area when there is room, otherwise just inside its bottom edge.
        let visible = screen.visibleFrame
        let below = global.minY - size.height - 12
        let y = below >= visible.minY ? below : max(global.minY, visible.minY) + 12
        let x = min(max(global.midX - size.width / 2, visible.minX + 12), visible.maxX - size.width - 12)
        pill = OverlayPanel(frame: CGRect(origin: CGPoint(x: x, y: y), size: size), level: .statusBar)
        pill.isMovableByWindowBackground = true
        pill.hasShadow = true
        pill.contentView = row
        outline.orderFrontRegardless()
        pill.orderFrontRegardless()
    }

    var pillView: NSView { pill.contentView! }

    func startClock() {
        let began = Date()
        time.stringValue = "0:00"
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [time] _ in
            time.stringValue = formatDuration(Int(Date().timeIntervalSince(began)))
        }
    }

    func close() {
        timer?.invalidate()
        outline.close()
        pill.close()
    }
}
