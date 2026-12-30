import AVFoundation
import AppKit
@testable import SnapperKit

// Runs the real library, clipboard, preview and history code on made-up files in a
// throwaway folder. It never touches the Desktop, the clipboard or the screen contents.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let root = FileManager.default.temporaryDirectory.appendingPathComponent("SnapperTests-\(UUID().uuidString)")
let desktop = root.appendingPathComponent("Desktop"), own = root.appendingPathComponent("Snapper")
var failures = 0

func check(_ name: String, _ passed: Bool) {
    print(passed ? "ok    \(name)" : "FAIL  \(name)")
    if !passed { failures += 1 }
}

func wait(_ seconds: TimeInterval, until ready: () -> Bool = { false }) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end, !ready() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
}

func makePicture(_ url: URL, _ width: Int, _ height: Int, _ color: NSColor) {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGradient(starting: color, ending: .white)!.draw(in: CGRect(x: 0, y: 0, width: width, height: height), angle: 60)
    ("\(width) × \(height)" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 40)])
    NSGraphicsContext.restoreGraphicsState()
    try! bitmap.representation(using: .png, properties: [:])!.write(to: url)
}

func snapshot(_ view: NSView, _ name: String) {
    view.layoutSubtreeIfNeeded()
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try! bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
}

try! FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
try! FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
Clipboard.board = NSPasteboard(name: NSPasteboard.Name("SnapperTests"))

// Library
makePicture(desktop.appendingPathComponent("Screenshot 2026-12-01 at 1.00.00\u{202F}PM.png"), 800, 500, .systemTeal)
makePicture(desktop.appendingPathComponent("holiday photo.png"), 300, 300, .systemPink)
try! "x".write(to: desktop.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
let library = Library(ownFolder: own, desktop: desktop)
var announced: [(Capture, Bool)] = []
library.onNew = { announced.append(($0, $1)) }
library.start()
wait(3) { !library.captures.isEmpty }
check("past Mac screenshots are listed, other Desktop files are not", library.captures.count == 1)
check("past screenshots are not announced as new", announced.isEmpty)

let temporary = temporaryFile("png")
makePicture(temporary, 1600, 900, .systemIndigo)
try! library.add(temporary, named: Capture.name(recording: false))
wait(3) { announced.count == 1 }
check("a Snapper capture is announced once, as its own", announced.count == 1 && announced[0].1)
check("the newest capture comes first", library.captures.first?.url.deletingLastPathComponent().lastPathComponent == "Snapper")

let hidden = desktop.appendingPathComponent(".Screenshot 2026-12-29 at 2.00.00 PM.png-a1")
makePicture(hidden, 640, 900, .systemOrange)
try! FileManager.default.moveItem(at: hidden, to: desktop.appendingPathComponent("Screenshot 2026-12-29 at 2.00.00\u{202F}PM.png"))
wait(3) { announced.count == 2 }
check("a new Cmd + Shift + 4 file is announced as macOS's", announced.count == 2 && !announced[1].1)

let second = temporaryFile("png"), third = temporaryFile("png")
makePicture(second, 200, 90, .systemGreen)
makePicture(third, 200, 90, .systemRed)
try! library.add(second, named: "Twice")
try! library.add(third, named: "Twice")
wait(3) { announced.count == 4 }
check("two captures with the same name are both kept", library.captures.count == 5)

// Clipboard
let picture = announced[0].0
Clipboard.copy([picture])
check("one screenshot is copied as a picture", NSImage(pasteboard: Clipboard.board)?.representations.first?.pixelsWide == 1600)
check("a picture is not also copied as a file", Clipboard.board.data(forType: .fileURL) == nil)
Clipboard.copy([picture, announced[1].0])
check("several captures are copied as files", Clipboard.board.readObjects(forClasses: [NSURL.self])?.count == 2)

// Names, times and video sizes
check("names match macOS", Library.isCaptureName(Capture.name(recording: true)) && Library.isCaptureName(Capture.name(recording: false)))
check("durations", formatDuration(5) == "0:05" && formatDuration(65) == "1:05" && formatDuration(3700) == "1:01:40")
let retina = Recorder.pixelSize(CGSize(width: 1470, height: 956), scale: 2)
let odd = Recorder.pixelSize(CGSize(width: 333, height: 101), scale: 1)
let huge = Recorder.pixelSize(CGSize(width: 2560, height: 1440), scale: 2)
check("video sizes are even and fit H.264", retina == (2940, 1912) && odd == (332, 100) && huge == (4096, 2304))

// Picking the area to record
func pick(from start: CGPoint, to end: CGPoint) -> [CGRect?] {
    let view = PickerView(frame: CGRect(x: 0, y: 0, width: 1000, height: 600))
    var picks: [CGRect?] = []
    view.onPick = { picks.append($0) }
    func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    view.mouseDown(with: event(.leftMouseDown, start))
    if start != end { view.mouseDragged(with: event(.leftMouseDragged, end)) }
    if end.x == 300 { snapshot(view, "area-picker.png") }
    view.mouseUp(with: event(.leftMouseUp, end))
    return picks
}
check("dragging picks that area", pick(from: CGPoint(x: 700, y: 400), to: CGPoint(x: 300, y: 150)) == [CGRect(x: 300, y: 150, width: 400, height: 250)])
check("clicking picks the whole screen", pick(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 5, y: 5)) == [CGRect(x: 0, y: 0, width: 1000, height: 600)])
check("a tiny drag picks nothing", pick(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 15, y: 15)).isEmpty)

// Preview
var copied: [Capture] = [], historyShown = 0
let previews = PreviewStack(actions: CaptureActions(copy: { copied += $0 })) { historyShown += 1 }
let area = CGRect(x: 20000, y: 20000, width: 1200, height: 800) // Off every display.
for (capture, _) in announced { previews.show(capture, copied: true, on: area) }
wait(2) { previews.panels.count == 3 }
wait(0.5)
check("at most three previews are stacked", previews.panels.count == 3)
check("previews sit in the bottom right corner", previews.panels.allSatisfy { abs($0.frame.maxX - (area.maxX - 20)) < 1 }
      && abs(previews.panels[0].frame.minY - (area.minY + 20)) < 1)
check("stacked previews don't overlap", zip(previews.panels, previews.panels.dropFirst()).allSatisfy { $0.frame.maxY < $1.frame.minY })
check("previews never take focus", previews.panels.allSatisfy { !$0.isKeyWindow })
previews.dismissAll()
wait(0.5)
check("previews can be dismissed", previews.panels.isEmpty)
previews.show(picture, copied: true, on: area)
wait(2) { previews.panels.count == 1 }
let card = previews.panels[0].contentView as! PreviewCard
snapshot(card, "preview.png")
card.setHovering(true)
snapshot(card, "preview-hover.png")
func button(_ title: String, in view: NSView) -> NSButton? {
    (view as? NSButton)?.title == title ? view as? NSButton : view.subviews.lazy.compactMap { button(title, in: $0) }.first
}
button("Copy", in: card)?.performClick(nil)
wait(0.5)
check("Copy on the preview copies and dismisses it", copied == [picture] && previews.panels.isEmpty)

// History
let history = HistoryWindow(library: library, actions: CaptureActions())
history.window.contentView!.layoutSubtreeIfNeeded()
wait(1)
snapshot(history.window.contentView!, "history.png")

// Converting and frames, on a made-up two second video with sound
Converter.tool = URL(fileURLWithPath: CommandLine.arguments[2])
final class Box<T>: @unchecked Sendable { var result: Result<T, Error>? }
func waitFor<T>(_ work: @escaping () async throws -> T) -> Result<T, Error> {
    let box = Box<T>()
    Task.detached {
        let value: Result<T, Error>
        do { value = .success(try await work()) } catch { value = .failure(error) }
        await MainActor.run { box.result = value }
    }
    wait(20) { box.result != nil }
    return box.result ?? .failure(SnapperError("took too long"))
}
func make(_ name: String, _ arguments: [String]) -> URL {
    let file = root.appendingPathComponent(name), process = Process()
    process.executableURL = Converter.tool
    process.arguments = ["-v", "error", "-y"] + arguments + [file.path]
    try! process.run()
    process.waitUntilExit()
    return file
}
func seconds(_ url: URL) -> Double { (try? waitFor { try await AVURLAsset(url: url).load(.duration).seconds }.get()) ?? 0 }
func hasSound(_ url: URL) -> Bool { !((try? waitFor { try await AVURLAsset(url: url).loadTracks(withMediaType: .audio) }.get()) ?? []).isEmpty }
let picture2 = ["-f", "lavfi", "-i", "testsrc=size=1281x721:rate=30:duration=2"], sound2 = ["-f", "lavfi", "-i", "sine=frequency=440:duration=2"]
let loud = make("loud.mov", picture2 + sound2 + ["-pix_fmt", "yuv444p", "-c:v", "libx264", "-vf", "crop=1280:720", "-pix_fmt", "yuv420p", "-c:a", "aac"])
let silent = make("silent.mp4", picture2 + ["-vf", "crop=1280:720", "-pix_fmt", "yuv420p", "-c:v", "libx264"])

let gif = try! waitFor { try await Converter.convert(loud, to: .gif) }.get()
let gifSource = CGImageSourceCreateWithURL(gif as CFURL, nil)!
check("a recording becomes a moving GIF, scaled down", CGImageSourceGetCount(gifSource) == 30 && CGImageSourceCreateImageAtIndex(gifSource, 0, nil)?.width == 960)
let back = try! waitFor { try await Converter.convert(gif, to: .mp4) }.get()
check("a GIF becomes an MP4 of the same length", abs(seconds(back) - 2) < 0.15)
let mp4 = try! waitFor { try await Converter.convert(loud, to: .mp4) }.get()
check("a MOV becomes an MP4 and keeps its sound", abs(seconds(mp4) - 2) < 0.15 && hasSound(mp4))
let mp3 = try! waitFor { try await Converter.convert(loud, to: .mp3) }.get()
check("the sound becomes an MP3", abs(seconds(mp3) - 2) < 0.15 && hasSound(mp3))
if case .failure(let error) = waitFor({ try await Converter.convert(silent, to: .mp3) }) {
    check("a silent recording says it has no sound", error.localizedDescription == "This recording has no sound.")
} else { check("a silent recording says it has no sound", false) }
check("each kind offers the right formats", Capture(url: loud, date: Date()).formats == [.gif, .mp4, .mp3]
      && Capture(url: silent, date: Date()).formats == [.gif, .mp3] && Capture(url: gif, date: Date()).formats == [.mp4])
Clipboard.copy([Capture(url: gif, date: Date())])
check("a GIF is copied as a file, so it keeps moving", Clipboard.board.data(forType: .fileURL) != nil && Clipboard.board.data(forType: .png) == nil)

let frames = try! waitFor { try await VideoFrames.load(silent) }.get()
check("every frame is found", frames.times.count == 60)
check("times map to the frame on screen", frames.index(at: frames.times[7]) == 7 && frames.index(at: CMTime(seconds: 0.99, preferredTimescale: 600)) == 29
      && frames.index(at: CMTime(seconds: 9, preferredTimescale: 600)) == 59)
let seventh = try! waitFor { try await frames.picture(7).png }.get(), eighth = try! waitFor { try await frames.picture(8).png }.get()
check("neighbouring frames are different pictures", seventh != eighth)
check("twelve frames are picked", frames.next(from: 55) == [55, 56, 57, 58, 59] && frames.spread().count == 12 && frames.spread().last == 59)
let sheet = try! waitFor { try await frames.sheet(frames.next(from: 6)) }.get()
try! sheet.png!.write(to: output.appendingPathComponent("frame-sheet.png"))
MainActor.assumeIsolated {
    let viewer = FrameViewer(frames: frames, size: CGSize(width: 1280, height: 720), save: { _, _ in }, report: { _ in })
    viewer.go(to: 7)
    viewer.go(to: viewer.index + 1)
    check("stepping moves one frame", viewer.index == 8)
    viewer.go(to: 500)
    check("stepping stops at the last frame", viewer.index == 59)
    snapshot(viewer.window.contentView!, "frame-viewer.png")
    viewer.window.close()
}
var soundThumbnail: Thumbnail?
Thumbnails.shared.load(Capture(url: mp3, date: Date()), pixels: 440) { soundThumbnail = $0 }
wait(3) { soundThumbnail != nil }
check("an MP3 gets a picture and its length", soundThumbnail?.badge == "MP3  0:02")
for file in [gif, back, mp4, mp3] { try? FileManager.default.removeItem(at: file) }

let barView = PickerView(frame: CGRect(x: 0, y: 0, width: 1000, height: 400))
barView.addBar()
snapshot(barView, "record-bar.png")
var pickedAll: CGRect?
barView.onPick = { pickedAll = $0 }
button("Record Entire Screen", in: barView)?.performClick(nil)
check("the button picks the entire screen", pickedAll == barView.bounds)

// Recording controls
MainActor.assumeIsolated {
    let frame = RecordingFrame(screen: NSScreen.screens[0], area: CGRect(x: 40000, y: 40000, width: 400, height: 300), onStop: {})
    frame.startClock()
    snapshot(frame.pillView, "recording-pill.png")
    frame.close()
}

// Trash: only the made-up file, which is then removed from the Trash again.
var trashed: URL?
NSWorkspace.shared.recycle([announced[3].0.url]) { moved, _ in trashed = moved.values.first }
wait(5) { trashed != nil && library.captures.count == 4 }
check("a trashed capture leaves the history", library.captures.count == 4)
if let trashed { try? FileManager.default.removeItem(at: trashed) }

print(failures == 0 ? "All tests passed" : "\(failures) failed")
try? FileManager.default.removeItem(at: root)
exit(failures == 0 ? 0 : 1)
