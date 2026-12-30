import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

private struct TranscriptMissing: Error {}

private final class ActivityFakeEngine: AgentEngine {
    private struct State {
        var listed: [String: [SessionSummary]] = [:]
        var history: [String: [HistoryEntry]] = [:]
        var transcripts: [URL: [HistoryEntry]] = [:]
        var sessions: [SuspendFakeSession] = []
        var closeEvents: [EngineEvent] = []
        var holdsHistory = false
        var heldHistory: [CheckedContinuation<Void, Never>] = []
    }

    let descriptor = EngineDescriptor(
        id: .fake, displayName: "Fake", cliName: "fake",
        capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: true, canStopTasks: true,
                                         changesModelInPlace: false, changesEffortInPlace: false,
                                         permissionModes: [], supportsFastMode: false,
                                         attachmentKinds: [], addsFoldersInPlace: false, opensAhead: true),
        bundledCatalog: .empty, companionApp: CompanionApp(name: "Other App", sessionLinkPrefix: "other://open?id="))
    private let state = Mutex(State())

    var sessions: [SuspendFakeSession] { state.withLock { $0.sessions } }

    func list(_ id: String, in folder: URL) {
        let summary = SessionSummary(id: id, engine: .fake, folder: folder, title: "Listed",
                                     updatedAt: Date(timeIntervalSince1970: 1000))
        state.withLock { $0.listed[folder.path, default: []].append(summary) }
    }

    func setHistory(_ entries: [HistoryEntry], of id: String) { state.withLock { $0.history[id] = entries } }
    func setTranscript(_ entries: [HistoryEntry], at url: URL) { state.withLock { $0.transcripts[url] = entries } }

    /// Sessions opened from now on yield these when closed, before `.ended`.
    func closeWith(_ events: [EngineEvent]) { state.withLock { $0.closeEvents = events } }

    /// Each `history(of:in:)` waits for `releaseHistory()`.
    func holdHistory() { state.withLock { $0.holdsHistory = true } }
    var isHoldingHistory: Bool { state.withLock { !$0.heldHistory.isEmpty } }
    func releaseHistory() {
        let waiters = state.withLock { state in
            state.holdsHistory = false
            defer { state.heldHistory = [] }
            return state.heldHistory
        }
        waiters.forEach { $0.resume() }
    }

    func availability() async -> EngineAvailability { .missing(cliName: "fake") }

    func open(_ request: SessionRequest) async throws -> any LiveSession {
        let session = SuspendFakeSession(closeEvents: state.withLock { $0.closeEvents })
        state.withLock { $0.sessions.append(session) }
        return session
    }

    func sessions(in folders: [URL]) async throws -> [SessionSummary] {
        state.withLock { state in folders.flatMap { state.listed[$0.path] ?? [] } }
    }

    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] {
        if state.withLock({ $0.holdsHistory }) {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                let passNow = state.withLock { state -> Bool in
                    guard state.holdsHistory else { return true }
                    state.heldHistory.append(waiter)
                    return false
                }
                if passNow { waiter.resume() }
            }
        }
        return state.withLock { $0.history[sessionID] ?? [] }
    }

    func deleteSession(_ sessionID: String, in folder: URL) async throws {
        state.withLock { state in
            for key in state.listed.keys { state.listed[key]?.removeAll { $0.id == sessionID } }
        }
    }

    func historyDirectories(for folder: URL) -> [URL] { [] }

    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] {
        guard case .transcript(let url) = output, let entries = state.withLock({ $0.transcripts[url] }) else {
            throw TranscriptMissing()
        }
        return entries
    }

    func catalog(in folder: URL) async throws -> EngineCatalog { .empty }
}

/// Each `sleep` waits until `resumeAll()`.
private final class ActivitySleeper: Sendable {
    private let state = Mutex<(waiting: [CheckedContinuation<Void, Never>], durations: [Duration])>(([], []))

    var waiting: Int { state.withLock { $0.waiting.count } }
    var durations: [Duration] { state.withLock { $0.durations } }

    func sleep(_ duration: Duration) async throws {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            state.withLock {
                $0.waiting.append(waiter)
                $0.durations.append(duration)
            }
        }
    }

    func resumeAll() {
        let waiters = state.withLock { state in
            defer { state.waiting = [] }
            return state.waiting
        }
        for waiter in waiters { waiter.resume() }
    }
}

private final class Clock: Sendable {
    private let value: Mutex<Date>

    init(_ start: Date) { value = Mutex(start) }

    var now: Date { value.withLock { $0 } }
    func set(_ date: Date) { value.withLock { $0 = date } }
}

@MainActor
final class WorkspaceActivityTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceActivityTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let engine = ActivityFakeEngine()
    private let folder = URL(fileURLWithPath: "/tmp/shuttle-activity/a", isDirectory: true)
    private let otherFolder = URL(fileURLWithPath: "/tmp/shuttle-activity/b", isDirectory: true)
    private let start = Date(timeIntervalSince1970: 10_000)
    private let clock: Clock
    private let sleeper = ActivitySleeper()
    private let saveSleeper = ActivitySleeper()

    init() {
        clock = Clock(start)
    }

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func makeWorkspace() -> Workspace {
        let clock = clock
        let sleeper = sleeper
        let workspace = Workspace(engines: [engine], storage: storage, now: { clock.now },
                                  sleep: { try await sleeper.sleep($0) })
        let saveSleeper = saveSleeper
        workspace.taskSaveSleep = { try await saveSleeper.sleep($0) }
        return workspace
    }

    private func tasksFile(_ id: String) -> URL {
        storage.appending(path: "tasks").appending(path: "\(id).json")
    }

    private func savedTasks(_ id: String) throws -> [TaskItem] {
        try JSONDecoder().decode([TaskItem].self, from: Data(contentsOf: tasksFile(id)))
    }

    private func window(_ key: String, _ fraction: Double) -> UsageWindow {
        UsageWindow(key: key, title: key, fraction: fraction, resetsAt: nil, severity: .warning)
    }

    /// A started session whose fake process reports `ref`'s id.
    private func liveSession(_ workspace: Workspace, in project: Project) async throws
        -> (SessionRef, SessionController, SuspendFakeSession) {
        let count = engine.sessions.count
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitFor { engine.sessions.count == count + 1 }
        let session = try #require(engine.sessions.last)
        let controller = await workspace.controller(for: ref)
        session.emit(.sessionStarted(id: ref.sessionID, model: nil))
        await waitFor { controller.model.sessionID == ref.sessionID }
        return (ref, controller, session)
    }

    // MARK: - Plan usage

    @Test func planUsageMergesAndPersists() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (_, _, session) = try await liveSession(workspace, in: project)
        let complete = PlanUsage(planName: "Max", windows: [window("session", 0.1), window("weekly_all", 0.2)],
                                 readAt: Date(timeIntervalSince1970: 20_000.25), isComplete: true)
        let partial = PlanUsage(planName: nil, windows: [window("session", 0.6)],
                                readAt: Date(timeIntervalSince1970: 20_100.75), isComplete: false)
        session.emit(.planUsage(complete))
        await waitFor { workspace.planUsage[.fake] == complete }
        session.emit(.planUsage(partial))
        let merged = partial.merged(onto: complete)
        await waitFor { workspace.planUsage[.fake] == merged }
        #expect(workspace.planUsage[.fake]?.windows.map(\.fraction) == [0.6, 0.2])
        #expect(workspace.planUsage[.fake]?.planName == "Max")

        await workspace.activityWritten()
        let reloaded = makeWorkspace()
        #expect(reloaded.planUsage[.fake] == merged)
        #expect(reloaded.planUsage[.fake]?.readAt == Date(timeIntervalSince1970: 20_100.75))
        workspace.terminateAllNow()
    }

    @Test func unreadableUsageFileIsIgnored() throws {
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let file = storage.appending(path: "usage.json")
        try Data("not json".utf8).write(to: file)
        #expect(makeWorkspace().planUsage.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: - Saved task lists

    @Test func taskListSavedAndRestored() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, controller, session) = try await liveSession(workspace, in: project)
        session.emit(backgroundTask("t1", "Build"))
        session.emit(backgroundTask("t2", "Test"))
        session.emit(.taskFinished(id: "t2", status: .completed, outputFile: nil, summary: "ok"))
        await waitFor { controller.model.tasks.count == 2 && controller.model.tasks[1].status == .completed }
        workspace.terminateAllNow()
        #expect(try savedTasks(ref.sessionID).map(\.id) == ["t1", "t2"])

        engine.list(ref.sessionID, in: folder)
        engine.setHistory([.userMessage(UserMessage(text: "hi")),
                           .event(backgroundTask("h1", "From history")),
                           .event(.taskFinished(id: "h1", status: .completed, outputFile: nil, summary: nil))],
                          of: ref.sessionID)
        let reloaded = makeWorkspace()
        await reloaded.refresh()
        let restored = await reloaded.controller(for: ref)
        #expect(restored.model.tasks.map(\.id) == ["h1", "t1", "t2"])
        #expect(restored.model.tasks.map(\.status) == [.completed, .ended, .completed])
        #expect(restored.model.tasks.last?.summary == "ok")
    }

    @Test func sessionWithoutSavedFileShowsNoTasks() async {
        let id = UUID().uuidString.lowercased()
        engine.list(id, in: folder)
        engine.setHistory([.userMessage(UserMessage(text: "hi"))], of: id)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let controller = await workspace.controller(for: SessionRef(engine: .fake, sessionID: id,
                                                                    projectID: project.id))
        #expect(controller.model.tasks.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: tasksFile(id).path))
    }

    @Test func taskSavesAreCoalesced() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, controller, session) = try await liveSession(workspace, in: project)
        session.emit(backgroundTask("t1", "Build"))
        await waitFor { controller.model.tasks.count == 1 }
        await workspace.activityWritten(flushingPending: false)
        #expect(try savedTasks(ref.sessionID).map(\.id) == ["t1"])
        await waitFor { saveSleeper.waiting == 1 }
        #expect(saveSleeper.durations == [.seconds(1)])

        session.emit(backgroundTask("t2", "Test"))
        await waitFor { controller.model.tasks.count == 2 }
        session.emit(.taskProgress(TaskProgress(id: "t2", activity: "Reading a.swift", output: nil)))
        await waitFor { controller.model.tasks[1].activity == "Reading a.swift" }
        await workspace.activityWritten(flushingPending: false)
        #expect(try savedTasks(ref.sessionID).map(\.id) == ["t1"])

        saveSleeper.resumeAll()
        await waitFor { (try? self.savedTasks(ref.sessionID).count) == 2 }
        await workspace.activityWritten(flushingPending: false)
        #expect(try savedTasks(ref.sessionID).last?.activity == "Reading a.swift")
        await waitFor { saveSleeper.waiting == 1 }
        saveSleeper.resumeAll()
        try await Task.sleep(for: .milliseconds(50))
        #expect(saveSleeper.waiting == 0)
        #expect(saveSleeper.durations.count == 2)
        workspace.terminateAllNow()
    }

    @Test func savedListKeepsRunningRowsAndTheNewest() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, controller, session) = try await liveSession(workspace, in: project)
        session.emit(backgroundTask("running", "Watch"))
        for index in 0..<205 {
            session.emit(backgroundTask("t\(index)", "Task \(index)"))
            session.emit(.taskFinished(id: "t\(index)", status: .completed, outputFile: nil, summary: nil))
        }
        await waitFor { controller.model.tasks.count == 206 && controller.model.tasks.last?.status == .completed }
        await workspace.activityWritten()
        let saved = try savedTasks(ref.sessionID)
        #expect(saved.count == 200)
        #expect(saved.first?.id == "running")
        #expect(saved.first?.status == .running)
        #expect(saved[1].id == "t6")
        #expect(saved.last?.id == "t204")
        workspace.terminateAllNow()
    }

    @Test func deleteRemovesSavedTasks() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, controller, session) = try await liveSession(workspace, in: project)
        session.emit(backgroundTask("t1", "Build"))
        session.emit(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil))
        await waitFor { controller.model.tasks.first?.status == .completed }
        await workspace.activityWritten()
        #expect(FileManager.default.fileExists(atPath: tasksFile(ref.sessionID).path))

        engine.list(ref.sessionID, in: folder)
        try await workspace.delete(ref)
        await workspace.activityWritten()
        #expect(!FileManager.default.fileExists(atPath: tasksFile(ref.sessionID).path))
    }

    @Test func forgettingAnUnsavedSessionRemovesItsFile() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = ref
        try FileManager.default.createDirectory(at: tasksFile(ref.sessionID).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: tasksFile(ref.sessionID))

        _ = workspace.changeFolder(of: ref, to: otherFolder)
        await workspace.activityWritten()
        #expect(!FileManager.default.fileExists(atPath: tasksFile(ref.sessionID).path))
        workspace.terminateAllNow()
    }

    // MARK: - Shown pictures

    /// A picture in a temporary folder, and a reply that shows it.
    private func makePicture() throws -> (file: URL, reply: EngineEvent) {
        let file = storage.appending(path: "work/a.png")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("one".utf8).write(to: file)
        return (file, .assistantText(messageID: "m1", text: "![a](\(file.path))"))
    }

    @Test func aShownPictureIsKeptUntilItsThreadIsDeleted() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, controller, session) = try await liveSession(workspace, in: project)
        let (file, reply) = try makePicture()
        session.emit(.turnStarted(.user))
        session.emit(reply)
        session.emit(.turnFinished(TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0,
                                              cacheReadTokens: 0, durationMs: nil, outcome: .completed)))
        await waitFor { !controller.model.isTurnRunning && controller.model.items.count == 1 }
        await workspace.activityWritten()
        try FileManager.default.removeItem(at: file)
        let copy = try #require(controller.pictures.find(file.path)?.fileURL)
        #expect(try Data(contentsOf: copy) == Data("one".utf8))

        engine.list(ref.sessionID, in: folder)
        engine.list(ref.sessionID, in: otherFolder)
        let other = SessionRef(engine: .fake, sessionID: ref.sessionID, projectID: workspace.addProject(otherFolder).id)
        let readOnly = await workspace.controller(for: other)
        #expect(readOnly.model.lastError?.contains("Continue it there") == true)
        #expect(readOnly.pictures.find(file.path)?.fileURL == copy)

        try await workspace.delete(ref)
        await workspace.activityWritten()
        #expect(!FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func openingASavedThreadKeepsWhatIsStillThere() async throws {
        let id = UUID().uuidString.lowercased()
        let (file, reply) = try makePicture()
        engine.list(id, in: folder)
        engine.setHistory([.userMessage(UserMessage(text: "hi")), .event(reply)], of: id)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        let controller = await workspace.controller(for: ref)
        await workspace.activityWritten()
        try FileManager.default.removeItem(at: file)
        #expect(controller.pictures.find(file.path) != nil)
        workspace.terminateAllNow()
    }

    private func keptPictures(of id: String) -> [String] {
        let files = FileManager.default.enumerator(atPath: storage.appending(path: "Shown Pictures/\(id)").path)
        return (files?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".png") }
            .map { ($0 as NSString).lastPathComponent }.sorted()
    }

    @Test func aForkKeepsOnlyItsOwnPicturesOnceItIsSaved() async throws {
        let id = UUID().uuidString.lowercased()
        let (file, reply) = try makePicture()
        let later = file.deletingLastPathComponent().appending(path: "later.png")
        try Data("two".utf8).write(to: later)
        let second = UserMessage(text: "again")
        engine.list(id, in: folder)
        engine.setHistory([.userMessage(UserMessage(text: "hi")), .event(.turnStarted(.user)), .event(reply),
                           .userMessage(second), .event(.turnStarted(.user)),
                           .event(.assistantText(messageID: "m2", text: "![b](\(later.path))"))], of: id)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        _ = await workspace.controller(for: ref)
        await workspace.activityWritten()
        try FileManager.default.removeItem(at: file.deletingLastPathComponent())
        #expect(keptPictures(of: id) == ["a.png", "later.png"])

        let fork = workspace.fork(ref, before: second.id).ref
        let controller = await workspace.controller(for: fork)
        await waitFor { engine.sessions.count == 1 }
        await workspace.activityWritten()
        #expect(keptPictures(of: fork.sessionID) == [])
        #expect(controller.pictures.find(file.path) != nil)

        let session = try #require(engine.sessions.last)
        session.emit(.turnStarted(.user))
        session.emit(.assistantText(messageID: "m3", text: "Done"))
        session.emit(.turnFinished(TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0,
                                             cacheReadTokens: 0, durationMs: nil, outcome: .completed)))
        await waitFor { !controller.model.isTurnRunning && controller.model.items.last?.id == "assistant-m3" }
        await workspace.activityWritten()
        #expect(keptPictures(of: fork.sessionID) == ["a.png"])
        workspace.terminateAllNow()
    }

    // MARK: - Forced writes

    /// Leaves `t2` only in the model: written once as `["t1"]`, then dirty while the cooldown holds.
    private func makeListDirty(_ workspace: Workspace, _ ref: SessionRef, _ controller: SessionController,
                               _ session: SuspendFakeSession) async throws {
        let cooling = saveSleeper.waiting
        session.emit(backgroundTask("t1", "Build"))
        await waitFor { controller.model.tasks.count == 1 }
        await waitFor { saveSleeper.waiting == cooling + 1 }
        session.emit(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil))
        session.emit(backgroundTask("t2", "Test"))
        session.emit(.taskFinished(id: "t2", status: .completed, outputFile: nil, summary: "dirty"))
        await waitFor { controller.model.tasks.last?.summary == "dirty" }
        await workspace.activityWritten(flushingPending: false)
        #expect(try savedTasks(ref.sessionID).map(\.id) == ["t1"])
    }

    @Test func quitWritesADirtyList() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, controller, session) = try await liveSession(workspace, in: project)
        try await makeListDirty(workspace, ref, controller, session)
        workspace.terminateAllNow()
        #expect(try savedTasks(ref.sessionID).map(\.id) == ["t1", "t2"])
        #expect(try savedTasks(ref.sessionID).last?.summary == "dirty")
    }

    @Test func suspendWritesADirtyList() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, controller, session) = try await liveSession(workspace, in: project)
        try await makeListDirty(workspace, ref, controller, session)
        workspace.startIdleShutdown(after: .seconds(60), checkEvery: .seconds(60))
        await waitFor { sleeper.waiting == 1 }
        clock.set(start.addingTimeInterval(120))
        sleeper.resumeAll()
        await waitFor { controller.isIdle }
        workspace.stopIdleShutdown()
        await workspace.activityWritten(flushingPending: false)
        #expect(try savedTasks(ref.sessionID).map(\.id) == ["t1", "t2"])
        workspace.terminateAllNow()
    }

    @Test func leavingASuspendedHistorySessionWritesItsDirtyList() async throws {
        let id = UUID().uuidString.lowercased()
        engine.list(id, in: folder)
        engine.setHistory([.userMessage(UserMessage(text: "earlier"))], of: id)
        engine.closeWith([backgroundTask("c1", "Close one"), backgroundTask("c2", "Close two")])
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.send("go")
        let session = try #require(engine.sessions.last)
        let messageID = try #require(session.sentInputs.first?.id)
        session.emit(.sessionStarted(id: id, model: nil))
        session.emit(.turnStarted(.user))
        session.emit(.userMessage(id: messageID, delivery: .started))
        session.emit(finished(.completed))
        await waitFor { controller.canSuspend }

        workspace.startIdleShutdown(after: .seconds(60), checkEvery: .seconds(60))
        await waitFor { sleeper.waiting == 1 }
        clock.set(start.addingTimeInterval(120))
        sleeper.resumeAll()
        await waitFor { controller.isIdle }
        workspace.stopIdleShutdown()
        await workspace.activityWritten(flushingPending: false)
        #expect(try savedTasks(id).map(\.id) == ["c1"])

        workspace.selection = nil
        #expect(workspace.hostedController(for: ref) == nil)
        await workspace.activityWritten(flushingPending: false)
        #expect(try savedTasks(id).map(\.id) == ["c1", "c2"])
    }

    @Test func reopeningAFinishedSessionWritesItsDirtyList() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, controller, session) = try await liveSession(workspace, in: project)
        try await makeListDirty(workspace, ref, controller, session)
        session.emit(.ended(exitCode: 1))
        await waitFor { !controller.mayHaveProcess }
        engine.list(ref.sessionID, in: folder)
        await workspace.refresh()

        let reopened = await workspace.controller(for: ref)
        #expect(reopened !== controller)
        #expect(reopened.model.tasks.map(\.id) == ["t1", "t2"])
        await workspace.activityWritten(flushingPending: false)
        #expect(try savedTasks(ref.sessionID).map(\.id) == ["t1", "t2"])
        workspace.terminateAllNow()
    }

    @Test func removingAProjectWritesADirtyList() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, controller, session) = try await liveSession(workspace, in: project)
        try await makeListDirty(workspace, ref, controller, session)
        try await workspace.removeProject(project.id)
        await workspace.activityWritten(flushingPending: false)
        #expect(try savedTasks(ref.sessionID).map(\.id) == ["t1", "t2"])
    }

    // MARK: - Lists still restoring

    /// A listed session with a saved row `s1`, whose history load is held while a send starts it.
    private func sessionStartedDuringRestore(_ workspace: Workspace, in project: Project) async throws
        -> (SessionRef, SessionController, SuspendFakeSession, Task<SessionController, Never>) {
        let id = UUID().uuidString.lowercased()
        engine.list(id, in: folder)
        engine.setHistory([.userMessage(UserMessage(text: "earlier"))], of: id)
        let saved = [TaskItem(id: "s1", kind: .command, description: "Saved", status: .completed)]
        try FileManager.default.createDirectory(at: tasksFile(id).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(saved).write(to: tasksFile(id))
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        engine.holdHistory()
        let opening = Task { await workspace.controller(for: ref) }
        await waitFor { engine.isHoldingHistory }
        let controller = try #require(workspace.hostedController(for: ref))
        await controller.send("go")
        let session = try #require(engine.sessions.last)
        let messageID = try #require(session.sentInputs.first?.id)
        session.emit(.sessionStarted(id: id, model: nil))
        session.emit(.userMessage(id: messageID, delivery: .started))
        session.emit(backgroundTask("t1", "Build"))
        session.emit(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil))
        await waitFor { controller.model.tasks.first?.status == .completed && !controller.isBusy }
        await workspace.activityWritten(flushingPending: false)
        #expect(try savedTasks(id).map(\.id) == ["s1"])
        return (ref, controller, session, opening)
    }

    @Test func quitMergesAListStillRestoring() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, controller, _, opening) = try await sessionStartedDuringRestore(workspace, in: project)
        workspace.terminateAllNow()
        #expect(try savedTasks(ref.sessionID).map(\.id) == ["t1", "s1"])

        engine.releaseHistory()
        _ = await opening.value
        #expect(controller.model.tasks.map(\.id) == ["t1", "s1"])
    }

    @Test func dropMergesAListStillRestoring() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, _, _, opening) = try await sessionStartedDuringRestore(workspace, in: project)
        try await workspace.removeProject(project.id)
        await workspace.activityWritten(flushingPending: false)
        #expect(try savedTasks(ref.sessionID).map(\.id) == ["t1", "s1"])
        engine.releaseHistory()
        _ = await opening.value
    }

    // MARK: - Files from other builds

    @Test func undecodableSavedRowsAreSkippedOnly() async throws {
        let id = UUID().uuidString.lowercased()
        engine.list(id, in: folder)
        engine.setHistory([.userMessage(UserMessage(text: "earlier"))], of: id)
        try FileManager.default.createDirectory(at: tasksFile(id).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(#"""
        [{"id": "g1", "kind": "command", "description": "One", "status": "completed"},
         {"kind": "command", "description": "No id"},
         42,
         {"id": "g2", "kind": "future", "status": "failed"}]
        """#.utf8).write(to: tasksFile(id))
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let controller = await workspace.controller(for: SessionRef(engine: .fake, sessionID: id,
                                                                    projectID: project.id))
        #expect(controller.model.tasks.map(\.id) == ["g1", "g2"])

        await controller.send("go")
        let session = try #require(engine.sessions.last)
        session.emit(.sessionStarted(id: id, model: nil))
        session.emit(backgroundTask("t3", "Build"))
        await waitFor { controller.model.tasks.count == 3 }
        await workspace.activityWritten(flushingPending: false)
        #expect(try savedTasks(id).map(\.id) == ["g1", "g2", "t3"])
        workspace.terminateAllNow()
    }

    @Test func usageFileFromAnotherBuildStillLoads() async throws {
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let file = storage.appending(path: "usage.json")
        try Data(#"""
        {"fake": {"planName": "Max", "readAt": 1000.5, "isComplete": true, "source": "future",
                    "windows": [{"key": "session", "title": "5-hour limit", "fraction": 0.5, "severity": "exhausted"},
                                {"key": "broken"},
                                {"key": "weekly_all", "title": "Weekly", "fraction": 0.2, "severity": "warning",
                                 "resetsAt": 2000}]},
         "other-fake": {"readAt": 3000, "windows": []},
         "unreadable": 7}
        """#.utf8).write(to: file)
        let workspace = makeWorkspace()
        let usage = try #require(workspace.planUsage[.fake])
        #expect(usage.planName == "Max")
        #expect(usage.readAt == Date(timeIntervalSinceReferenceDate: 1000.5))
        #expect(usage.isComplete)
        #expect(usage.windows == [
            UsageWindow(key: "session", title: "5-hour limit", fraction: 0.5, resetsAt: nil, severity: .normal),
            UsageWindow(key: "weekly_all", title: "Weekly", fraction: 0.2,
                        resetsAt: Date(timeIntervalSinceReferenceDate: 2000), severity: .warning),
        ])
        #expect(workspace.planUsage[.otherFake] == nil)

        let project = workspace.addProject(folder)
        let (_, _, session) = try await liveSession(workspace, in: project)
        session.emit(.planUsage(PlanUsage(planName: "Pro", windows: [], readAt: start, isComplete: true)))
        await waitFor { workspace.planUsage[.fake]?.planName == "Pro" }
        await workspace.activityWritten()
        let saved = try JSONDecoder().decode([String: PlanUsage].self, from: Data(contentsOf: file))
        #expect(Set(saved.keys) == ["fake", "other-fake"])
        #expect(saved["other-fake"]?.readAt == Date(timeIntervalSinceReferenceDate: 3000))
        workspace.terminateAllNow()
    }

    // MARK: - Companion app

    @Test func companionLinkNeedsSavedHistoryAndNamesTheSession() async throws {
        engine.list("saved", in: folder)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let saved = SessionRef(engine: .fake, sessionID: "saved", projectID: project.id)
        #expect(workspace.companionLink(to: saved)?.url == URL(string: "other://open?id=saved"))
        #expect(workspace.companionLink(to: saved)?.app.name == "Other App")
        let (unsaved, controller, _) = try await liveSession(workspace, in: project)
        await controller.send("not saved yet")
        #expect(workspace.hasSavedHistory(unsaved))
        #expect(workspace.companionLink(to: unsaved) == nil)
        workspace.terminateAllNow()
    }

    @Test func onlyAnIdleSessionIsReleasedForItsCompanionApp() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (idleRef, idle, idleSession) = try await liveSession(workspace, in: project)
        let (busyRef, busy, busySession) = try await liveSession(workspace, in: project)
        busySession.emit(backgroundTask("t1", "Build"))
        await waitFor { busy.model.tasks.count == 1 }

        try await workspace.releaseForCompanion(idleRef)
        #expect(!idle.mayHaveProcess && idleSession.closeCalls == 1)
        await #expect(throws: SessionIsRunning()) { try await workspace.releaseForCompanion(busyRef) }
        #expect(!busy.isIdle && busySession.closeCalls == 0)
        workspace.terminateAllNow()
    }

    @Test func aReleasedSessionReloadsWhatItsCompanionAppAdded() async throws {
        engine.list("saved", in: folder)
        engine.setHistory([.userMessage(UserMessage(text: "here"))], of: "saved")
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: "saved", projectID: project.id)
        workspace.selection = ref
        #expect(await workspace.controller(for: ref).model.items.count == 1)

        try await workspace.releaseForCompanion(ref)
        #expect(workspace.selection == nil)
        engine.setHistory([.userMessage(UserMessage(text: "here")), .userMessage(UserMessage(text: "there"))],
                          of: "saved")
        #expect(await workspace.controller(for: ref).model.items.count == 2)
        workspace.terminateAllNow()
    }

    // MARK: - Idle shutdown

    @Test func leavingASessionOpenedByTypingClosesItAndReadsItAfreshOnReturn() async throws {
        let id = UUID().uuidString.lowercased()
        engine.list(id, in: folder)
        engine.setHistory([.userMessage(UserMessage(text: "earlier"))], of: id)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        controller.openAhead()
        await waitFor { controller.canSuspend }
        workspace.selection = nil
        await waitFor { engine.sessions.first?.closeCalls == 1 }
        #expect(engine.sessions.first?.closeCalls == 1)

        engine.setHistory([.userMessage(UserMessage(text: "earlier")), .userMessage(UserMessage(text: "elsewhere"))],
                          of: id)
        workspace.selection = ref
        let returned = await workspace.controller(for: ref)
        #expect(returned !== controller && returned.model.items.count == 2)

        returned.openAhead()
        await returned.send("mine")
        workspace.selection = nil
        #expect(workspace.hostedController(for: ref) === returned, "a session that got a message stays")
        workspace.terminateAllNow()
    }

    @Test func aProcessThatGotNoMessageClosesAfterFiveMinutes() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (_, used, usedSession) = try await liveSession(workspace, in: project)
        let messageID = Task { await used.send("hi") }
        await waitFor { !usedSession.sentInputs.isEmpty }
        await messageID.value
        usedSession.emit(.turnStarted(.user))
        usedSession.emit(finished(.completed))
        await waitFor { used.canSuspend }
        let unused = await workspace.controller(for: workspace.newSession(in: project.id, engine: .fake))
        await waitFor { unused.canSuspend }

        workspace.startIdleShutdown(after: .seconds(1200), checkEvery: .seconds(60))
        for (seconds, isClosed) in [(299.0, false), (301, true)] {
            await waitFor { sleeper.waiting == 1 }
            clock.set(start.addingTimeInterval(seconds))
            sleeper.resumeAll()
            await waitFor { sleeper.waiting == 1 }
            #expect(unused.isIdle == isClosed, "after \(seconds) s")
        }
        #expect(!used.isIdle)
        workspace.terminateAllNow()
    }

    @Test func idleShutdownSuspendsOnlyIdleSessions() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (_, idle, idleSession) = try await liveSession(workspace, in: project)
        let (_, running, runningSession) = try await liveSession(workspace, in: project)
        let (_, recent, recentSession) = try await liveSession(workspace, in: project)
        runningSession.emit(backgroundTask("t1", "Build"))
        await waitFor { running.model.tasks.count == 1 }
        #expect(idle.canSuspend && recent.canSuspend && !running.canSuspend)

        workspace.startIdleShutdown(after: .seconds(1200), checkEvery: .seconds(60))
        await waitFor { sleeper.waiting == 1 }
        #expect(sleeper.durations == [.seconds(60)])

        let later = start.addingTimeInterval(1300)
        clock.set(later)
        recentSession.emit(.fastModeChanged(isOn: false, unavailableReason: nil))
        await waitFor { recent.lastActivityAt == later }

        sleeper.resumeAll()
        await waitFor { idle.isIdle }
        #expect(idleSession.closeCalls == 1)
        #expect(idle.canSend)
        await waitFor { sleeper.waiting == 1 }
        #expect(runningSession.closeCalls == 0)
        #expect(recentSession.closeCalls == 0)
        #expect(!running.isIdle && !recent.isIdle)

        workspace.stopIdleShutdown()
        clock.set(start.addingTimeInterval(10_000))
        sleeper.resumeAll()
        try await Task.sleep(for: .milliseconds(50))
        #expect(recentSession.closeCalls == 0)
        #expect(sleeper.waiting == 0)
        #expect(sleeper.durations.count == 2)
        workspace.terminateAllNow()
    }

    private func scheduled(_ seconds: TimeInterval, survivesRestart: Bool = true) -> EngineEvent {
        .scheduledRuns([ScheduledRun(id: "job", at: start.addingTimeInterval(seconds),
                                     survivesRestart: survivesRestart)])
    }

    private func checkIdle(at seconds: TimeInterval) async {
        await waitFor { sleeper.waiting == 1 }
        clock.set(start.addingTimeInterval(seconds))
        sleeper.resumeAll()
        await waitFor { sleeper.waiting == 1 }
    }

    @Test func aSessionWithAScheduledRunIsNotShutDown() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (_, waiting, session) = try await liveSession(workspace, in: project)
        session.emit(scheduled(3600))
        await waitFor { !waiting.model.scheduledRuns.isEmpty }
        #expect(workspace.scheduledRunCount == 1)
        workspace.startIdleShutdown(after: .seconds(1200), checkEvery: .seconds(60))

        await checkIdle(at: 3000)
        #expect(session.closeCalls == 0)

        session.emit(.scheduledRuns([]))
        await waitFor { waiting.model.scheduledRuns.isEmpty }
        #expect(workspace.scheduledRunCount == 0)
        await checkIdle(at: 6000)
        #expect(waiting.isIdle && session.closeCalls == 1)
        workspace.terminateAllNow()
    }

    @Test func aScheduledRunThatNeverCameHoldsASessionForADay() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (_, waiting, session) = try await liveSession(workspace, in: project)
        session.emit(scheduled(3600))
        await waitFor { !waiting.model.scheduledRuns.isEmpty }
        workspace.startIdleShutdown(after: .seconds(1200), checkEvery: .seconds(60))

        await checkIdle(at: 3600 + 86_000)
        #expect(session.closeCalls == 0)
        await checkIdle(at: 3600 + 86_500)
        #expect(waiting.isIdle && workspace.scheduledRunCount == 0)
        workspace.terminateAllNow()
    }

    @Test func aNewCLIStartsAtOnceForASessionWhoseRunsSurviveIt() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (_, waiting, session) = try await liveSession(workspace, in: project)
        session.emit(scheduled(3600))
        await waitFor { !waiting.model.scheduledRuns.isEmpty }
        workspace.noteOutdatedSessions(of: .fake)
        await workspace.suspendOutdatedSessions()
        #expect(session.closeCalls == 1)
        await waitFor { engine.sessions.count == 2 }
        #expect(!waiting.isIdle && workspace.scheduledRunCount == 1)
        workspace.terminateAllNow()
    }

    @Test func aNewCLIWaitsForRunsThatWouldBeLost() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (_, waiting, session) = try await liveSession(workspace, in: project)
        session.emit(scheduled(3600, survivesRestart: false))
        await waitFor { !waiting.model.scheduledRuns.isEmpty }
        workspace.noteOutdatedSessions(of: .fake)
        await workspace.suspendOutdatedSessions()
        #expect(session.closeCalls == 0)
        session.emit(.scheduledRuns([]))
        await waitFor { waiting.model.scheduledRuns.isEmpty }
        await workspace.suspendOutdatedSessions()
        #expect(waiting.isIdle && engine.sessions.count == 1)
        workspace.terminateAllNow()
    }

    @Test func aSessionWithAScheduledRunCanMoveToTheOtherApp() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, waiting, session) = try await liveSession(workspace, in: project)
        session.emit(scheduled(3600))
        await waitFor { !waiting.model.scheduledRuns.isEmpty }
        try await workspace.releaseForCompanion(ref)
        #expect(session.closeCalls == 1 && engine.sessions.count == 1)
        #expect(workspace.hostedController(for: ref) == nil)
        workspace.terminateAllNow()
    }

    @Test func quitStopsTheIdleCheck() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (_, controller, session) = try await liveSession(workspace, in: project)
        workspace.startIdleShutdown(after: .seconds(60), checkEvery: .seconds(60))
        await waitFor { sleeper.waiting == 1 }
        workspace.terminateAllNow()
        clock.set(start.addingTimeInterval(120))
        sleeper.resumeAll()
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.closeCalls == 0)
        #expect(!controller.isIdle)
        #expect(sleeper.waiting == 0)
    }

    @Test func suspendedHistorySessionKeepsItsTasksWhenReselected() async throws {
        let id = UUID().uuidString.lowercased()
        engine.list(id, in: folder)
        engine.setHistory([.userMessage(UserMessage(text: "earlier"))], of: id)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.send("go")
        let session = try #require(engine.sessions.last)
        let messageID = try #require(session.sentInputs.first?.id)
        session.emit(.sessionStarted(id: id, model: nil))
        session.emit(.turnStarted(.user))
        session.emit(.userMessage(id: messageID, delivery: .started))
        session.emit(backgroundTask("t1", "Build"))
        session.emit(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil))
        session.emit(finished(.completed))
        await waitFor { controller.canSuspend }

        workspace.startIdleShutdown(after: .seconds(60), checkEvery: .seconds(60))
        await waitFor { sleeper.waiting == 1 }
        clock.set(start.addingTimeInterval(120))
        sleeper.resumeAll()
        await waitFor { controller.isIdle }
        workspace.stopIdleShutdown()

        workspace.selection = nil
        let reselected = await workspace.controller(for: ref)
        #expect(reselected !== controller)
        #expect(reselected.model.tasks.map(\.id) == ["t1"])
        #expect(reselected.model.tasks.first?.status == .completed)
        workspace.terminateAllNow()
    }

    // MARK: - Running work, notices, transcripts

    @Test func runningWorkCountSumsSessions() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (_, first, firstSession) = try await liveSession(workspace, in: project)
        let (_, second, secondSession) = try await liveSession(workspace, in: project)
        #expect(workspace.runningWorkCount == 0)

        firstSession.emit(.turnStarted(.user))
        firstSession.emit(backgroundTask("a", "Build"))
        secondSession.emit(backgroundTask("b", "Test"))
        await waitFor { first.model.runningWorkCount == 2 && second.model.runningWorkCount == 1 }
        #expect(workspace.runningWorkCount == 3)

        firstSession.emit(finished(.completed))
        secondSession.emit(.taskFinished(id: "b", status: .completed, outputFile: nil, summary: nil))
        await waitFor { first.model.runningWorkCount == 1 && second.model.runningWorkCount == 0 }
        #expect(workspace.runningWorkCount == 1)
        workspace.terminateAllNow()
    }

    @Test func noticesCarryRefTitleAndAgent() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        var received: [SessionNoticeEvent] = []
        workspace.onNotice = { received.append($0) }
        let (ref, _, session) = try await liveSession(workspace, in: project)
        session.emit(.turnStarted(.user))
        session.emit(finished(.completed))
        await waitFor { received.count == 1 }
        workspace.rename(ref, to: "Release notes")
        session.emit(backgroundTask("t1", "Build"))
        session.emit(.taskFinished(id: "t1", status: .failed, outputFile: nil, summary: nil))
        await waitFor { received.count == 2 }

        #expect(received == [
            SessionNoticeEvent(ref: ref, sessionTitle: "New session", agentName: "Fake",
                               notice: .replyFinished(failed: false, followsTask: false)),
            SessionNoticeEvent(ref: ref, sessionTitle: "Release notes", agentName: "Fake",
                               notice: .taskFinished(title: "Build", failed: true)),
        ])
        workspace.terminateAllNow()
    }

    @Test func aWaitingSessionIsActive() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let (ref, controller, session) = try await liveSession(workspace, in: project)
        #expect(!workspace.isActive(ref))
        session.emit(.turnStarted(.user))
        await waitFor { controller.model.isTurnRunning }
        #expect(workspace.isActive(ref))
        session.emit(finished(.completed))
        await waitFor { !controller.model.isTurnRunning }
        #expect(!workspace.isActive(ref))

        let cards: [ApprovalRequest.Kind] = [
            .tool(name: "Bash", summary: "make", detail: nil, sessionRule: nil, switchMode: nil),
            .questions([]),
            .plan(text: "Plan", approvals: []),
        ]
        for (index, kind) in cards.enumerated() {
            session.emit(.turnStarted(.user))
            session.emit(.approvalRequested(ApprovalRequest(id: "c\(index)", toolCallID: nil, kind: kind)))
            session.emit(finished(.completed))
            await waitFor { controller.model.pendingApprovals.count == 1 && !controller.model.isTurnRunning }
            #expect(!workspace.isRunning(ref))
            #expect(workspace.isActive(ref))
            session.emit(.approvalWithdrawn(id: "c\(index)"))
            await waitFor { controller.model.pendingApprovals.isEmpty }
            #expect(!workspace.isActive(ref))
        }
        workspace.terminateAllNow()
    }

    @Test func transcriptControllerLoadsEntries() async {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folder)
        let ref = SessionRef(engine: .fake, sessionID: UUID().uuidString.lowercased(), projectID: project.id)
        let url = URL(fileURLWithPath: "/tmp/shuttle-activity/agent.jsonl")
        engine.setTranscript([.userMessage(UserMessage(text: "Review it")),
                              .event(.assistantText(messageID: "m1", text: "Looks fine"))], at: url)

        let controller = await workspace.transcriptController(for: .transcript(url), of: ref)
        #expect(controller?.isReadOnly == true)
        #expect(controller?.model.items.count == 2)
        #expect(controller?.request.folder == project.folder)
        #expect(controller?.canSend == false)

        let missing = URL(fileURLWithPath: "/tmp/shuttle-activity/missing.jsonl")
        #expect(await workspace.transcriptController(for: .transcript(missing), of: ref) == nil)
    }
}
