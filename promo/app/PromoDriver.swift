#if SHUTTLE_PERF
import AppKit
import AVFoundation
import ClaudeEngine
import CodexEngine
import ObjectiveC
import ScreenCaptureKit
import ShuttleCore
import ShuttleUI
import Synchronization

@MainActor
final class PerfDriver {
    private static let size = NSSize(width: 1000, height: 740)
    /// Seconds each session has been waiting when the film begins.
    nonisolated static let clock = PromoClock()

    private let workspace: Workspace
    private let storage: URL
    private var window: NSWindow!
    private var recorder: Recorder!

    static func prepareStorage() -> URL {
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
        UserDefaults.standard.set(false, forKey: "activityPanelShown")
        UserDefaults.standard.set(ThreadDensity.summary.rawValue, forKey: ThreadDensity.storageKey)
        let storage = FileManager.default.temporaryDirectory.appending(path: "shuttle-promo-\(UUID().uuidString)")
        let projects = PromoSession.allCases.map { session in
            let folder = storage.appending(path: session.rawValue)
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return ["id": UUID().uuidString, "folder": folder.absoluteString, "name": session.rawValue, "thread": session.thread]
        }
        let settings = Dictionary(uniqueKeysWithValues: PromoSession.allCases.map { session in
            (session.rawValue, session.engine == .claude
                ? ["model": "opus", "effort": "medium", "permissionMode": "default"]
                : ["model": "gpt-6.3-astra", "effort": "medium", "permissionMode": "workspace"])
        })
        let state: [String: Any] = ["projects": projects, "noFolderIndex": projects.count, "sessionSettings": settings]
        try! JSONSerialization.data(withJSONObject: state).write(to: storage.appending(path: "workspace.json"))
        return storage
    }

    init(workspace: Workspace, storage: URL) {
        self.workspace = workspace
        self.storage = storage
        looksActive()
    }

    func start() {
        NSApp.appearance = NSAppearance(named: .aqua)
        Task {
            do {
                try await play()
                finish(0)
            } catch {
                FileHandle.standardError.write(Data("\(error)\n".utf8))
                finish(1)
            }
        }
    }

    private func finish(_ code: Int32) -> Never {
        try? FileManager.default.removeItem(at: storage)
        exit(code)
    }

    // MARK: - The take

    private func play() async throws {
        try await setUpWindow()
        await workspace.refresh()
        for session in PromoSession.allCases {
            Self.clock.set(back: session.waited)
            workspace.selection = ref(session)
            let controller = await workspace.controller(for: ref(session))
            await controller.send(session.prompt)
            try await pause(0.6)
        }
        Self.clock.set(back: 0)
        workspace.selection = ref(.infra)
        try await pause(3)

        recorder = try await Recorder(window: window, to: output)
        try await pause(1)
        mark("wide")
        try await pause(3)

        try await show(.storefront, for: 2.4)
        press("1", 18)
        try await pause(3)

        try await show(.api, for: 2.4)
        press("2", 19)
        try await pause(3)

        try await show(.web, for: 2.2)
        press("\t", 48)
        try await pause(0.6)
        for letter in "It’s Friday." {
            (window.firstResponder as? NSTextView)?.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0))
            mark("type")
            try await pause(0.055)
        }
        try await pause(0.5)
        press("\r", 36)
        try await pause(3)

        try await show(.ingest, for: 2.4)
        press("1", 18)
        try await pause(3)

        workspace.selection = ref(.storefront)
        mark("working")
        try await pause(7)
        try await recorder.finish()
    }

    private var output: URL { URL(fileURLWithPath: UserDefaults.standard.string(forKey: "out")!) }

    private func show(_ session: PromoSession, for seconds: Double) async throws {
        workspace.selection = ref(session)
        mark(session.rawValue)
        try await pause(seconds / 2)
        window.makeFirstResponder(textBox(in: window.contentView))
        try await pause(seconds / 2)
    }

    private func press(_ characters: String, _ code: UInt16) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, characters: characters,
                                              charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
        }
        mark("press")
    }

    private func mark(_ name: String) {
        print(String(format: "%@ %.4f", name, recorder.now))
        fflush(stdout)
    }

    private func ref(_ session: PromoSession) -> SessionRef {
        let project = workspace.projects.first { $0.name == session.rawValue }!
        return SessionRef(engine: session.engine, sessionID: session.rawValue, projectID: project.id)
    }

    private func textBox(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor { return text }
        return view.subviews.lazy.compactMap(textBox(in:)).first
    }

    private func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }

    // MARK: - Window

    private func setUpWindow() async throws {
        for _ in 0..<100 where window == nil {
            window = NSApp.windows.first { $0.identifier?.rawValue == AppDelegate.mainWindowID }
            try await pause(0.1)
        }
        let screen = (window.screen ?? NSScreen.main!).visibleFrame
        window.setFrame(NSRect(origin: NSPoint(x: screen.maxX - Self.size.width, y: screen.minY), size: Self.size), display: true)
        window.level = .floating
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        try await pause(1)
    }

    /// Draws the window as the front one, so it needn't take the keyboard from whoever uses this Mac.
    private func looksActive() {
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        for name in ["_hasActiveAppearance", "_hasActiveAppearanceIgnoringKeyFocus", "_hasKeyAppearance", "_hasMainAppearance",
                     "hasKeyAppearance", "hasMainAppearance", "isKeyWindow", "isMainWindow"] {
            if let method = class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)) {
                method_setImplementation(method, imp_implementationWithBlock(yes))
            }
        }
    }
}

nonisolated final class PromoClock: Sendable {
    private let back = Mutex(0.0)
    func set(back seconds: Double) { back.withLock { $0 = seconds } }
    var now: Date { Date().addingTimeInterval(-back.withLock { $0 }) }
}

// MARK: - Recording its own window, which needs no permission

private nonisolated final class Recorder: NSObject, SCStreamOutput, @unchecked Sendable {
    private struct NoWindow: Error {}

    private let queue = DispatchQueue(label: "promo.frames")
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private var stream: SCStream!
    private var first: CMTime?
    private var frames = 0

    init(window: NSWindow, to url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let number = await CGWindowID(window.windowNumber)
        let size = await window.frame.size
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes4444,
            AVVideoWidthKey: Int(size.width * 2), AVVideoHeightKey: Int(size.height * 2),
        ])
        input.expectsMediaDataInRealTime = true
        super.init()
        writer.add(input)
        let content = try await SCShareableContent.currentProcess
        guard let own = content.windows.first(where: { $0.windowID == number }) else { throw NoWindow() }
        let setup = SCStreamConfiguration()
        setup.width = Int(size.width * 2)
        setup.height = Int(size.height * 2)
        setup.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        setup.pixelFormat = kCVPixelFormatType_32BGRA
        setup.showsCursor = false
        setup.ignoreShadowsSingleWindow = true
        setup.queueDepth = 8
        stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: own), configuration: setup, delegate: nil)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
    }

    var now: Double {
        queue.sync { first.map { CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()) - $0) } ?? 0 }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferGetImageBuffer(buffer) != nil else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(buffer)
        if first == nil {
            first = time
            writer.startWriting()
            writer.startSession(atSourceTime: time)
        }
        if input.isReadyForMoreMediaData, input.append(buffer) { frames += 1 }
    }

    func finish() async throws {
        try await stream.stopCapture()
        input.markAsFinished()
        await writer.finishWriting()
        print("frames \(queue.sync { frames })")
        if let error = writer.error { throw error }
    }
}
#endif
