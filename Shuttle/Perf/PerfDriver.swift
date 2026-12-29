#if SHUTTLE_PERF
import AppKit
import ShuttleCore
import ShuttleUI

// See docs/notes/implementation-notes.md#measuring
@MainActor
final class PerfDriver {
    nonisolated static let folderName = "Perf"

    enum Scene: String {
        case idle, working, scroll_200, stream_200, panel_200, send_200, `switch`, start_send, stream_new
    }

    private struct Failure: Error {
        let reason: String

        init(_ reason: String) { self.reason = reason }
    }

    private static let size = NSSize(width: 1240, height: 780)
    private static let panelKey = "activityPanelShown"
    private static let returnKey: UInt16 = 36

    private let workspace: Workspace
    private let project: Project
    private let storage: URL
    private var awake: (any NSObjectProtocol)?
    private var window: NSWindow!

    /// Before any view reads a setting.
    static func prepareStorage() -> URL {
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
        UserDefaults.standard.set(true, forKey: panelKey)
        UserDefaults.standard.set(ThreadDensity.summary.rawValue, forKey: ThreadDensity.storageKey)
        let storage = FileManager.default.temporaryDirectory.appending(path: "shuttle-perf-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: storage.appending(path: folderName),
                                                 withIntermediateDirectories: true)
        return storage
    }

    init(workspace: Workspace, storage: URL) {
        self.workspace = workspace
        self.storage = storage
        project = workspace.addProject(storage.appending(path: Self.folderName))
        workspace.selection = ref(PerfEngine.long)
    }

    func start() {
        awake = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled], reason: "Measuring")
        Task {
            do {
                guard let scene = UserDefaults.standard.string(forKey: "scene").flatMap(Scene.init) else {
                    throw Failure("Pass -scene with one of the scenes in PerfDriver.swift.")
                }
                try await setUpWindow()
                let line = try await play(scene)
                print(line)
                fflush(stdout)
                finish(0)
            } catch {
                FileHandle.standardError.write(Data("\((error as? Failure)?.reason ?? "\(error)")\n".utf8))
                finish(1)
            }
        }
    }

    /// Not `terminate`, which asks first while something runs.
    private func finish(_ code: Int32) -> Never {
        try? FileManager.default.removeItem(at: storage)
        exit(code)
    }

    // MARK: - Scenes

    private func play(_ scene: Scene) async throws -> String {
        switch scene {
        case .idle:
            try await show(PerfEngine.long, rows: PerfHistory.longRows)
            return try await measure(scene) { try await pause(10) }
        case .working:
            try await show(PerfEngine.short, rows: PerfHistory.shortRows)
            try send(PerfMessage.wait)
            try await waitForTurn(running: true)
            try await pause(1.5)
            return try await measure(scene) {
                try await pause(8)
                guard try await isTurnRunning() else { throw Failure("The tool ended before the measurement did.") }
            }
        case .scroll_200:
            try await show(PerfEngine.long, rows: PerfHistory.longRows)
            return try await measure(scene) { try await scroll() }
        case .stream_200:
            try await warmUp(PerfEngine.long, rows: PerfHistory.longRows)
            return try await measure(scene) {
                try send(PerfMessage.stream)
                try await waitForTurn(running: true)
                try await waitForTurn(running: false)
                try await pause(0.5)
            }
        case .panel_200:
            try await show(PerfEngine.long, rows: PerfHistory.longRows)
            return try await measure(scene) {
                for step in 0..<20 {
                    UserDefaults.standard.set(step % 2 == 1, forKey: Self.panelKey)
                    try await pause(0.7)
                }
            }
        case .send_200:
            try await warmUp(PerfEngine.long, rows: PerfHistory.longRows)
            return try await measure(scene) {
                for _ in 0..<5 {
                    try send(PerfMessage.brief)
                    try await waitForTurn(running: true)
                    try await waitForTurn(running: false)
                    try await pause(0.8)
                }
            }
        case .switch:
            try await show(PerfEngine.long, rows: PerfHistory.longRows)
            return try await measure(scene) {
                for step in 0..<10 {
                    workspace.selection = ref(step % 2 == 0 ? PerfEngine.short : PerfEngine.long)
                    try await pause(1)
                }
            }
        case .start_send:
            try await show(PerfEngine.short, rows: PerfHistory.shortRows)
            workspace.selection = workspace.newSession(in: project.id, engine: PerfEngine.id)
            try await pause(3)
            return try await measure(scene) {
                try send(PerfMessage.brief)
                try await waitForTurn(running: true)
                try await waitForTurn(running: false)
                try await pause(1.5)
            }
        case .stream_new:
            try await show(PerfEngine.short, rows: PerfHistory.shortRows)
            workspace.selection = workspace.newSession(in: project.id, engine: PerfEngine.id)
            try await pause(2)
            try send(PerfMessage.paced)
            try await waitForTurn(running: true)
            try await pause(2)
            return try await measure(scene) {
                try await pause(9)
                guard try await isTurnRunning() else { throw Failure("The reply ended before the measurement did.") }
            }
        }
    }

    private func show(_ sessionID: String, rows expected: Int) async throws {
        await workspace.refresh()
        workspace.selection = ref(sessionID)
        for _ in 0..<100 {
            try await pause(0.1)
            guard rowCount(try await controller()) == expected else { continue }
            try await pause(3)
            return
        }
        throw Failure("\(sessionID) has \(rowCount(try await controller())) rows, not \(expected).")
    }

    /// Opens the session's process, which only its first message does.
    private func warmUp(_ sessionID: String, rows: Int) async throws {
        try await show(sessionID, rows: rows)
        try send(PerfMessage.brief)
        try await waitForTurn(running: true)
        try await waitForTurn(running: false)
        try await pause(2)
    }

    // MARK: - What a user does

    private func send(_ text: String) throws {
        guard let box = textBox(in: window.contentView) else { throw Failure("The message box wasn't found.") }
        window.makeFirstResponder(box)
        box.insertText(text, replacementRange: box.selectedRange())
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: "\r",
                                         charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: Self.returnKey)
            window.sendEvent(event!)
        }
    }

    /// Up for 5 s and back down, one event for each frame at 60 Hz.
    private func scroll() async throws {
        let start = ContinuousClock.now
        let steps = 600
        for step in 0..<steps {
            let phase: Int64 = step % 300 == 0 ? 1 : step % 300 == 299 ? 4 : 2
            try scroll(by: phase == 4 ? 0 : step < 300 ? 40 : -40, phase: phase)
            try await Task.sleep(until: start + .microseconds((step + 1) * 1_000_000 / 60))
        }
    }

    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void

    /// Private, since the public API makes no scroll event with a place in a window, which hit testing needs.
    private static let setWindowLocation: SetWindowLocation? = {
        let everyImage = UnsafeMutableRawPointer(bitPattern: -2)
        return dlsym(everyImage, "CGEventSetWindowLocation").map { unsafeBitCast($0, to: SetWindowLocation.self) }
    }()

    private func scroll(by points: Int32, phase: Int64) throws {
        guard let place = Self.setWindowLocation, let windowNumber = CGEventField(rawValue: 51),
              let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points,
                                  wheel2: 0, wheel3: 0) else { throw Failure("No scroll event could be made.") }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(windowNumber, value: Int64(window.windowNumber))
        place(event, CGPoint(x: 560, y: 300))
        guard let event = NSEvent(cgEvent: event), event.window === window else {
            throw Failure("The scroll event has no window.")
        }
        NSApp.sendEvent(event)
    }

    // MARK: - State

    private func ref(_ sessionID: String) -> SessionRef {
        SessionRef(engine: PerfEngine.id, sessionID: sessionID, projectID: project.id)
    }

    private func controller() async throws -> SessionController {
        guard let selection = workspace.selection else { throw Failure("No session is selected.") }
        return await workspace.controller(for: selection)
    }

    private func isTurnRunning() async throws -> Bool { try await controller().model.isTurnRunning }

    private func rowCount(_ controller: SessionController) -> Int {
        ThreadRows.build(model: controller.model, density: .summary).count
    }

    private func waitForTurn(running: Bool) async throws {
        let controller = try await controller()
        for _ in 0..<600 {
            if controller.model.isTurnRunning == running { return }
            try await pause(0.05)
        }
        throw Failure("The turn never \(running ? "started" : "ended").")
    }

    private func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }

    // MARK: - Window

    private func setUpWindow() async throws {
        for _ in 0..<100 {
            window = NSApp.windows.first { $0.identifier?.rawValue == AppDelegate.mainWindowID }
            if window != nil { break }
            try await pause(0.1)
        }
        guard window != nil, let screen = (window.screen ?? NSScreen.main)?.visibleFrame else {
            throw Failure("The window never opened.")
        }
        guard screen.width >= Self.size.width, screen.height >= Self.size.height else {
            throw Failure("The screen is too small for a window of 1240 by 780.")
        }
        window.setFrame(NSRect(origin: NSPoint(x: screen.minX, y: screen.maxY - Self.size.height), size: Self.size),
                        display: true)
        window.level = .floating
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        try await pause(1)
    }

    private func checkWindow() throws {
        guard window.occlusionState.contains(.visible), window.frame.size == Self.size else {
            throw Failure("The window must stay in view at 1240 by 780.")
        }
    }

    private func textBox(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let text = view as? NSTextView, text.isEditable, !text.isFieldEditor { return text }
        return view.subviews.lazy.compactMap(textBox(in:)).first
    }

    // MARK: - Measuring

    private func measure(_ scene: Scene, _ body: () async throws -> Void) async throws -> String {
        try checkWindow()
        let server = try WindowServer()
        let loop = BusyLoop()
        let serverBefore = try server.cpuSeconds()
        let start = ContinuousClock.now
        let before = Usage.now()
        loop.start()
        try await body()
        loop.stop()
        let after = Usage.now()
        let seconds = (ContinuousClock.now - start) / .seconds(1)
        let serverSeconds = try server.cpuSeconds() - serverBefore
        try checkWindow()
        return String(format: "scene=%@ minstr=%.0f cpu_pct=%.2f ws_pct=%.1f main_max_ms=%.1f main_over16=%d mem_mb=%.0f",
                      scene.rawValue, Double(after.instructions - before.instructions) / 1_000_000,
                      (after.cpuSeconds - before.cpuSeconds) / seconds * 100, serverSeconds / seconds * 100,
                      loop.longest * 1000, loop.over16, Double(after.footprint) / 1_000_000)
    }
}

private struct Usage {
    let instructions: UInt64
    let cpuSeconds: Double
    let footprint: UInt64

    static func now() -> Usage {
        var info = rusage_info_v4()
        withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                _ = proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        var timebase = mach_timebase_info()
        mach_timebase_info(&timebase)
        let ticks = Double(info.ri_user_time + info.ri_system_time)
        return Usage(instructions: info.ri_instructions,
                     cpuSeconds: ticks * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000,
                     footprint: info.ri_phys_footprint)
    }
}

private struct WindowServer {
    private struct Unreadable: Error {}

    private let pid: String

    init() throws {
        pid = try Self.output("/usr/bin/pgrep", ["-x", "WindowServer"])
    }

    /// From its total, since `%cpu` is an average that fades over a minute.
    func cpuSeconds() throws -> Double {
        let parts = try Self.output("/bin/ps", ["-o", "cputime=", "-p", pid]).split(separator: ":").map(String.init)
        let numbers = parts.compactMap(Double.init)
        guard !numbers.isEmpty, numbers.count == parts.count else { throw Unreadable() }
        return numbers.reduce(0) { $0 * 60 + $1 }
    }

    private static func output(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// How long the main run loop works between two waits.
@MainActor
private final class BusyLoop {
    private(set) var longest = 0.0
    private(set) var over16 = 0
    private var wokeAt: CFAbsoluteTime?
    private var observers: [CFRunLoopObserver] = []

    func start() {
        wokeAt = CFAbsoluteTimeGetCurrent()
        let woke = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, .min) { _, _ in
            MainActor.assumeIsolated { self.wokeAt = CFAbsoluteTimeGetCurrent() }
        }
        let waits = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, .max) { _, _ in
            MainActor.assumeIsolated { self.note() }
        }
        observers = [woke, waits].compactMap { $0 }
        for observer in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
    }

    func stop() {
        note()
        for observer in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observers = []
    }

    private func note() {
        guard let wokeAt else { return }
        let busy = CFAbsoluteTimeGetCurrent() - wokeAt
        self.wokeAt = nil
        longest = max(longest, busy)
        if busy > 1.0 / 60 { over16 += 1 }
    }
}
#endif
