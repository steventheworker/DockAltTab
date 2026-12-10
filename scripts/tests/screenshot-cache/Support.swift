import Cocoa
import ScreenCaptureKit
import Darwin

// Only application dependencies are shimmed; run.zsh extracts production cache/queue code unchanged.
class App {
    static var isTerminating = false
    static var appIsBeingUsed = true
}
enum RefreshCausedBy { case refreshOnlyThumbnailsAfterShowUi, refreshUiAfterExternalEvent }
class Window {
    var cgWindowId: CGWindowID?
    var size: CGSize? = CGSize(width: 100, height: 100)
    var debugId: String { String(cgWindowId ?? 0) }
    init(_ id: CGWindowID) { cgWindowId = id }
    func refreshThumbnail(_ thumbnail: Thumbnail) {}
}
enum Thumbnail { case pixelBuffer(CVPixelBuffer) }
class Windows { static var list = [Window]() }
class ScreenRecordingPermission { static var canCapture = false }
class WindowCaptureExclusion { static func isSystemAlertContentWindow(_ window: Window) -> Bool { false } }
class Logger {
    static func debug(_ message: () -> Any?) {}
    static func error(_ message: () -> Any?) { print(message() as Any) }
}
class BackgroundWork {
    static var screenshotsQueue = LabeledOperationQueue("screenshots", .userInteractive, 8)
    static func addPotentialThreadCount(_ count: Int) {}
}
extension SCStreamConfiguration {
    static func forWindow(_ scWindow: SCWindow, _ window: Window, _ video: Bool) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = 128
        config.height = 128
        return config
    }
}
extension CMSampleBuffer { func pixelBuffer() -> CVPixelBuffer? { imageBuffer } }

final class ContentResult {
    private let lock = NSLock()
    private var content: SCShareableContent?
    func set(_ value: SCShareableContent?) { lock.lock(); defer { lock.unlock() }; content = value }
    func get() -> SCShareableContent? { lock.lock(); defer { lock.unlock() }; return content }
}

@main
struct CaptureProbe {
    static func main() {
        setbuf(stdout, nil)
        guard #available(macOS 14.4, *) else { fatalError("Requires current-process ScreenCaptureKit enumeration (macOS 14.4+)") }
        let mode = CommandLine.arguments.dropFirst().first ?? "cache"
        let rounds = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2])! : 300
        NSApplication.shared.setActivationPolicy(.accessory)
        let ownedWindows = makeWindows()
        defer { ownedWindows.forEach { $0.close() } }
        let content = getContent()
        let windows = content.windows
        precondition(windows.count >= 32)
        if mode == "serial" { BackgroundWork.screenshotsQueue.maxConcurrentOperationCount = 1 }
        print("mode=\(mode) rounds=\(rounds) windows=\(windows.count) concurrency=\(BackgroundWork.screenshotsQueue.maxConcurrentOperationCount)")
        verifySnapshots(windows)
        stress(content, rounds)
        verifySnapshots(windows)
        print("PASS operations=\(rounds * 34); snapshots, invalidation, replacement, classification")
    }

    private static func makeWindows() -> [NSWindow] {
        (0..<96).map { index in
            let window = NSWindow(contentRect: NSRect(x: 20 + index % 12 * 12, y: 100 + index / 12 * 12, width: 100, height: 80), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "DAT Cache Test \(index)"
            window.isReleasedWhenClosed = false
            window.orderFront(nil)
            return window
        }
    }

    @available(macOS 14.4, *)
    private static func getContent() -> SCShareableContent {
        let result = ContentResult()
        let ready = DispatchSemaphore(value: 0)
        Task.detached {
            do { result.set(try await SCShareableContent.currentProcess) }
            catch { print("Content error: \(error)") }
            ready.signal()
        }
        precondition(ready.wait(timeout: .now() + 15) == .success, "Content request timed out")
        guard let content = result.get() else { fatalError("No shareable content") }
        return content
    }

    @available(macOS 14.0, *)
    private static func verifySnapshots(_ windows: [SCWindow]) {
        WindowCaptureScreenshots.testReplace(windows)
        let snapshot = WindowCaptureScreenshots.testSnapshot()
        let id = windows[0].windowID
        WindowCaptureScreenshots.invalidate(id)
        WindowCaptureScreenshots.invalidate(nil)
        BackgroundWork.screenshotsQueue.waitUntilAllOperationsAreFinished()
        precondition(snapshot[id] != nil)
        precondition(WindowCaptureScreenshots.testSnapshot()[id] == nil)
        let (cached, missing) = WindowCaptureScreenshots.testClassify([id, windows[1].windowID])
        precondition(cached.map { $0.windowID } == [windows[1].windowID])
        precondition(missing == [id])
        WindowCaptureScreenshots.testReplace([])
        precondition(WindowCaptureScreenshots.testSnapshot().isEmpty)
        precondition(snapshot.count == Set(windows.map { $0.windowID }).count)
        WindowCaptureScreenshots.testReplace([windows[0], windows[0]])
        precondition(WindowCaptureScreenshots.testSnapshot().count == 1)
    }

    @available(macOS 14.0, *)
    private static func stress(_ content: SCShareableContent, _ rounds: Int) {
        let windows = content.windows
        let targets = windows.map { Window($0.windowID) }
        WindowCaptureScreenshots.testReplace(windows)
        for _ in 0..<rounds {
            BackgroundWork.screenshotsQueue.addOperation {
                WindowCaptureScreenshots.testReplace(content.windows)
            }
            WindowCaptureScreenshots.oneTimeScreenshots(targets, .refreshUiAfterExternalEvent)
            for window in windows.prefix(32) { WindowCaptureScreenshots.invalidate(window.windowID) }
        }
        BackgroundWork.screenshotsQueue.waitUntilAllOperationsAreFinished()
    }
}
