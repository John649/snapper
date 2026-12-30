import AppKit

/// Takes pictures with macOS's own `screencapture`, so selecting an area feels
/// exactly like Cmd + Shift + 4, including Space to pick a window and Esc to cancel.
final class Screenshotter {
    private var running = false

    func captureArea(done: @escaping (URL) -> Void) {
        run(["-i", "-o"], done)
    }

    func captureScreen(_ screen: NSScreen, done: @escaping (URL) -> Void) {
        let area = screen.globalTopLeftFrame
        run(["-R\(Int(area.minX)),\(Int(area.minY)),\(Int(area.width)),\(Int(area.height))"], done)
    }

    private func run(_ arguments: [String], _ done: @escaping (URL) -> Void) {
        guard !running else { return }
        let file = temporaryFile("png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = arguments + [file.path]
        process.terminationHandler = { _ in
            DispatchQueue.main.async {
                self.running = false
                // No file means the selection was cancelled.
                if FileManager.default.fileExists(atPath: file.path) { done(file) }
            }
        }
        do {
            try process.run()
            running = true
        } catch {
            NSLog("Snapper could not start screencapture: \(error)")
        }
    }
}

func temporaryFile(_ type: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("Snapper-\(UUID().uuidString).\(type)")
}

extension NSScreen {
    static var underMouse: NSScreen {
        screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? main ?? screens[0]
    }

    /// The frame with (0, 0) at the top left of the main display, as CoreGraphics uses it.
    var globalTopLeftFrame: CGRect {
        CGRect(x: frame.minX, y: NSScreen.screens[0].frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    var displayID: CGDirectDisplayID {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
    }
}
