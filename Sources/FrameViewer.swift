import AVFoundation
import AppKit

/// The exact frames of a video. Screen recordings have uneven frame times, so they are read, not calculated.
struct VideoFrames {
    let url: URL
    let times: [CMTime]

    static func load(_ url: URL) async throws -> VideoFrames {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw SnapperError("This file has no video.") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.startReading()
        var times: [CMTime] = []
        while let sample = output.copyNextSampleBuffer() {
            let time = CMSampleBufferGetOutputPresentationTimeStamp(sample)
            if CMSampleBufferGetNumSamples(sample) > 0, time.isNumeric, time >= .zero { times.append(time) }
        }
        guard !times.isEmpty else { throw reader.error ?? SnapperError("This video has no frames.") }
        return VideoFrames(url: url, times: times.sorted())
    }

    /// The frame on screen at a time: the last one that has started.
    func index(at time: CMTime) -> Int {
        var low = 0, high = times.count
        while low < high {
            let middle = (low + high) / 2
            if times[middle] <= time { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }

    func picture(_ index: Int, largest: CGSize = .zero) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = largest
        return try await generator.image(at: times[index]).image
    }

    func label(_ index: Int) -> String {
        let seconds = times[index].seconds
        return "\(formatDuration(Int(seconds)))\(String(format: ".%02d", Int(seconds * 100) % 100))  ·  frame \((index + 1).formatted())"
    }

    /// Up to twelve frames in one picture, each with its time, for pasting into a chat.
    func sheet(_ indexes: [Int]) async throws -> CGImage {
        var pictures: [CGImage] = []
        for index in indexes { pictures.append(try await picture(index, largest: CGSize(width: 640, height: 640))) }
        guard let first = pictures.first else { throw SnapperError("There are no frames to copy.") }
        let columns = min(pictures.count, first.width >= first.height ? 3 : 4), rows = (pictures.count + columns - 1) / columns
        let gap = 8, caption = 26, width = first.width, height = first.height + caption
        guard let context = CGContext(data: nil, width: columns * (width + gap) + gap, height: rows * (height + gap) + gap, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
        context.setFillColor(CGColor(gray: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (place, picture) in pictures.enumerated() {
            let x = gap + place % columns * (width + gap)
            let y = context.height - (place / columns + 1) * (height + gap)
            context.draw(picture, in: CGRect(x: x, y: y + caption, width: picture.width, height: picture.height))
            (label(indexes[place]) as NSString).draw(at: CGPoint(x: x + 4, y: y + 4), withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.white])
        }
        guard let sheet = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return sheet
    }

    func next(from index: Int) -> [Int] { Array(index..<min(index + 12, times.count)) }

    func spread() -> [Int] {
        let count = min(12, times.count)
        return count < 2 ? Array(0..<count) : (0..<count).map { $0 * (times.count - 1) / (count - 1) }
    }
}

/// Steps through a video one frame at a time, and copies or saves frames.
@MainActor
final class FrameViewer: NSObject, NSWindowDelegate {
    let window: NSWindow
    var onClose: () -> Void = {}

    private let frames: VideoFrames
    private let save: (CGImage, String) -> Void
    private let report: (Error) -> Void
    private let player: AVPlayer
    private let slider = NSSlider()
    private let label = NSTextField(labelWithString: "")
    private let message = NSTextField(labelWithString: "")
    private var playButton: NSButton!
    private var observer: Any?
    private var seeking = false
    private(set) var index = 0

    init(frames: VideoFrames, size: CGSize, save: @escaping (CGImage, String) -> Void, report: @escaping (Error) -> Void) {
        self.frames = frames
        self.save = save
        self.report = report
        player = AVPlayer(url: frames.url)
        let room = NSScreen.underMouse.visibleFrame.size
        let scale = min(room.width * 0.7 / size.width, room.height * 0.7 / size.height, 1)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: max(860, size.width * scale), height: max(300, size.height * scale) + 84),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = frames.url.lastPathComponent
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 860, height: 360)
        window.delegate = self
        buildLayout()
        window.center()
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.player.rate != 0 { self.index = self.frames.index(at: time) }
                self.update()
            }
        }
        go(to: 0)
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.contentView)
    }

    func windowWillClose(_ notification: Notification) {
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        onClose()
    }

    // MARK: Moving

    func go(to target: Int) {
        player.pause()
        index = min(max(target, 0), frames.times.count - 1)
        update()
        seek()
    }

    /// Holding an arrow key asks for frames faster than they decode, so only the latest one is fetched.
    private func seek() {
        guard !seeking else { return }
        seeking = true
        let target = index
        player.seek(to: frames.times[target], toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seeking = false
                if self.index != target, self.player.rate == 0 { self.seek() }
            }
        }
    }

    @objc private func previous() { go(to: index - 1) }
    @objc private func next() { go(to: index + 1) }
    @objc private func scrub() { go(to: slider.integerValue) }

    @objc private func togglePlay() {
        if player.rate != 0 { return go(to: index) }
        if index == frames.times.count - 1 { go(to: 0) }
        player.play()
        update()
    }

    private func update() {
        slider.integerValue = index
        label.stringValue = "\(frames.label(index)) of \(frames.times.count.formatted())"
        playButton.image = NSImage(systemSymbolName: player.rate == 0 ? "play.fill" : "pause.fill", accessibilityDescription: "Play or pause")
    }

    // MARK: Copying and saving

    @objc private func copyFrame() {
        let index = index
        work("Frame copied") { try await self.frames.picture(index) } then: { Clipboard.copy($0) }
    }

    @objc private func saveFrame() {
        let index = index, name = "\(frames.url.deletingPathExtension().lastPathComponent) frame \(index + 1)"
        work("Frame saved") { try await self.frames.picture(index) } then: { self.save($0, name) }
    }

    private func copySheet(_ indexes: [Int]) {
        work("\(indexes.count) frames copied") { try await self.frames.sheet(indexes) } then: { Clipboard.copy($0) }
    }

    private func work(_ done: String, _ make: @escaping () async throws -> CGImage, then use: @escaping (CGImage) -> Void) {
        Task {
            do {
                use(try await make())
                message.stringValue = done
                try? await Task.sleep(for: .seconds(2))
                if message.stringValue == done { message.stringValue = "" }
            } catch { report(error) }
        }
    }

    // MARK: Layout

    private func buildLayout() {
        let video = PlayerView(player: player)
        func button(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!, target: self, action: action)
            button.toolTip = tip
            return button
        }
        playButton = button("play.fill", "Play or pause (Space)", #selector(togglePlay))
        let back = button("backward.frame.fill", "Previous frame (←, or Shift + ← for 10)", #selector(previous))
        let forward = button("forward.frame.fill", "Next frame (→, or Shift + → for 10)", #selector(next))
        slider.minValue = 0
        slider.maxValue = Double(max(1, frames.times.count - 1))
        slider.target = self
        slider.action = #selector(scrub)
        slider.refusesFirstResponder = true
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        message.textColor = .secondaryLabelColor
        let sheet = NSPopUpButton(frame: .zero, pullsDown: true)
        sheet.addItem(withTitle: "Copy 12 Frames")
        sheet.menu?.addItem(ActionItem("Next 12 from Here") { [unowned self] in copySheet(frames.next(from: index)) })
        sheet.menu?.addItem(ActionItem("12 Across the Whole Video") { [unowned self] in copySheet(frames.spread()) })
        let copy = NSButton(title: "Copy Frame", target: self, action: #selector(copyFrame))
        let save = NSButton(title: "Save Frame", target: self, action: #selector(saveFrame))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [back, playButton, forward, label, message, spacer, copy, save, sheet])
        ([back, playButton, forward, copy, save, sheet] as [NSControl]).forEach { $0.refusesFirstResponder = true }

        let content = FrameKeys()
        content.onStep = { [unowned self] in go(to: index + $0) }
        content.onPlay = { [unowned self] in togglePlay() }
        content.onCopy = { [unowned self] in copyFrame() }
        for view in [video, slider, bar] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            video.topAnchor.constraint(equalTo: content.topAnchor),
            video.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            video.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            slider.topAnchor.constraint(equalTo: video.bottomAnchor, constant: 8),
            slider.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            slider.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            bar.topAnchor.constraint(equalTo: slider.bottomAnchor, constant: 8),
            bar.leadingAnchor.constraint(equalTo: slider.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: slider.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        window.contentView = content
    }

    private final class PlayerView: NSView {
        init(player: AVPlayer) {
            super.init(frame: .zero)
            let layer = AVPlayerLayer(player: player)
            layer.backgroundColor = .black
            self.layer = layer
            wantsLayer = true
        }

        required init?(coder: NSCoder) { fatalError() }
    }
}

/// Arrow keys step, Space plays, Cmd + C copies the frame.
final class FrameKeys: NSView {
    var onStep: (Int) -> Void = { _ in }
    var onPlay: () -> Void = {}
    var onCopy: () -> Void = {}

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let size = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: onStep(-size)
        case 124: onStep(size)
        case 49: if !event.isARepeat { onPlay() }
        default: super.keyDown(with: event)
        }
    }

    @objc func copy(_ sender: Any?) { onCopy() }
}
