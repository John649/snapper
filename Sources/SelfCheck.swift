import AppKit

/// `open -n Snapper.app --args --self-check <folder>` takes one small screenshot and a short
/// recording with the app's own permissions, writes them, a GIF, an MP3, a picture of the frame viewer and a report to the folder, and quits.
@MainActor
enum SelfCheck {
    static var requestedFolder: URL? {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--self-check"), flag + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[flag + 1])
    }

    private static let recorder = Recorder()
    private static let screenshotter = Screenshotter()
    private static var lines: [String] = []

    static func run(in folder: URL) {
        lines = ["permission: \(CGPreflightScreenCaptureAccess())"]
        guard CGPreflightScreenCaptureAccess() else { return finish(folder) }
        let screen = NSScreen.screens[0]
        screenshotter.captureScreen(screen) { file in
            keep(file, as: folder.appendingPathComponent("screen.png"))
            recorder.onStateChange = {
                guard recorder.state == .recording else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { recorder.stop() }
            }
            recorder.onFinish = { result in
                switch result {
                case .success(let file):
                    let video = folder.appendingPathComponent("area.mp4")
                    keep(file, as: video)
                    convert(video, in: folder)
                case .failure(let error):
                    lines.append("recording failed: \(error)")
                    finish(folder)
                }
            }
            recorder.start(screen: screen, area: CGRect(x: 200, y: 200, width: 640, height: 360), sound: true)
        }
    }

    private static func convert(_ video: URL, in folder: URL) {
        Task {
            for format in [RecordingFormat.gif, .mp3] {
                do { keep(try await Converter.convert(video, to: format), as: folder.appendingPathComponent("area.\(format.rawValue)")) }
                catch { lines.append("\(format.title) failed: \(error)") }
            }
            await showFrames(video, in: folder)
            finish(folder)
        }
    }

    /// Opens the frame viewer on the recording and takes a picture of that window.
    private static func showFrames(_ video: URL, in folder: URL) async {
        do {
            let frames = try await VideoFrames.load(video)
            let viewer = FrameViewer(frames: frames, size: CGSize(width: 1280, height: 720), save: { _, _ in }, report: { _ in })
            // Without taking focus, so it never catches keys meant for the app in use.
            viewer.window.orderFrontRegardless()
            viewer.go(to: 40)
            try await Task.sleep(for: .seconds(1))
            lines.append("viewer: frame \(viewer.index + 1) of \(frames.times.count)")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l\(viewer.window.windowNumber)", folder.appendingPathComponent("viewer.png").path]
            try process.run()
            process.waitUntilExit()
            viewer.window.close()
        } catch { lines.append("viewer failed: \(error)") }
    }

    private static func keep(_ file: URL, as target: URL) {
        do {
            try FileManager.default.moveItem(at: file, to: target)
            lines.append("saved \(target.lastPathComponent)")
        } catch {
            lines.append("could not save \(target.lastPathComponent): \(error)")
        }
    }

    private static func finish(_ folder: URL) {
        try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }
}
