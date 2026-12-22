import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

private final class WorkspaceLiveSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let inputs = Mutex<[String]>([])
    private let terminations = Mutex(0)
    private let closes = Mutex(0)
    private let holdsClose: Bool
    private let canUndo: Bool
    private let heldClose = Mutex<CheckedContinuation<Void, Never>?>(nil)

    /// `holdsClose`: `close()` waits until `terminateNow()`.
    init(holdsClose: Bool = false, canUndo: Bool = false) {
        (events, continuation) = AsyncStream.makeStream()
        self.holdsClose = holdsClose
        self.canUndo = canUndo
    }

    var sent: [String] { inputs.withLock { $0 } }
    var terminateNowCalls: Int { terminations.withLock { $0 } }
    var closeCalls: Int { closes.withLock { $0 } }
    var isHoldingClose: Bool { heldClose.withLock { $0 != nil } }

    func emit(_ event: EngineEvent) { continuation.yield(event) }

    func send(_ input: UserInput) async throws { inputs.withLock { $0.append(input.text) } }
    func perform(_ control: SessionControl) async throws {}
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {}
    func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo {
        FileUndo(canUndo: canUndo, files: [], error: nil)
    }
    func close() async {
        closes.withLock { $0 += 1 }
        if holdsClose {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                heldClose.withLock { $0 = waiter }
            }
        }
        continuation.yield(.ended(exitCode: 0))
        continuation.finish()
    }
    func terminateNow() {
        terminations.withLock { $0 += 1 }
        heldClose.withLock { held in
            held?.resume()
            held = nil
        }
    }
}

private struct Deletion: Equatable {
    let sessionID: String
    let folder: URL
}

private struct DeleteFailure: Error, Equatable {
    let message: String
}

private struct OpenRefused: LocalizedError {
    var errorDescription: String? { "The agent could not start." }
}

private final class WorkspaceEngine: AgentEngine {
    private struct State {
        var sessions: [String: [SessionSummary]] = [:]
        var history: [String: [HistoryEntry]] = [:]
        var requests: [SessionRequest] = []
        var opened: [WorkspaceLiveSession] = []
        var deletions: [Deletion] = []
        var unclosedAtDelete: [Int] = []
        var holdsCloses = false
        var failsOpens = false
        var deleteFailure: DeleteFailure?
        var holdsDeletes = false
        var heldDelete: CheckedContinuation<Void, Never>?
        var holdsNextListing = false
        var heldListing: CheckedContinuation<Void, Never>?
        var directories: [String: [URL]] = [:]
        var listings: [String: Int] = [:]
    }

    let descriptor: EngineDescriptor
    private let state = Mutex(State())

    init(canUndoFiles: Bool = false, bundledCatalog: EngineCatalog = .empty) {
        descriptor = EngineDescriptor(
            id: .fake, displayName: "Fake", cliName: "fake",
            capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                             changesModelInPlace: false, changesEffortInPlace: false,
                                             canUndoFiles: canUndoFiles, permissionModes: [],
                                             supportsFastMode: false, attachmentKinds: [], addsFoldersInPlace: false),
            bundledCatalog: bundledCatalog)
    }

    var requests: [SessionRequest] { state.withLock { $0.requests } }
    var opened: [WorkspaceLiveSession] { state.withLock { $0.opened } }
    var deletions: [Deletion] { state.withLock { $0.deletions } }
    /// For each `deleteSession`, how many opened sessions had not been closed yet.
    var unclosedAtDelete: [Int] { state.withLock { $0.unclosedAtDelete } }

    /// Sessions opened from now on hold their `close()` until `terminateNow()`.
    func holdCloses() { state.withLock { $0.holdsCloses = true } }

    func failOpens(_ fails: Bool) { state.withLock { $0.failsOpens = fails } }

    func list(_ id: String, title: String, updatedAt: Date = Date(timeIntervalSince1970: 1000), in folder: URL) {
        let summary = SessionSummary(id: id, engine: .fake, folder: folder, title: title, updatedAt: updatedAt)
        state.withLock { $0.sessions[folder.path, default: []].append(summary) }
    }

    func setHistory(_ entries: [HistoryEntry], of id: String) {
        state.withLock { $0.history[id] = entries }
    }

    func failDeletes(_ failure: DeleteFailure) {
        state.withLock { $0.deleteFailure = failure }
    }

    func unlist(_ id: String) {
        state.withLock { state in
            for key in state.sessions.keys { state.sessions[key]?.removeAll { $0.id == id } }
        }
    }

    /// Each `deleteSession` waits for `releaseDelete()`.
    func holdDeletes() { state.withLock { $0.holdsDeletes = true } }
    var isHoldingDelete: Bool { state.withLock { $0.heldDelete != nil } }
    func releaseDelete() {
        state.withLock { state in
            state.holdsDeletes = false
            state.heldDelete?.resume()
            state.heldDelete = nil
        }
    }

    /// The next `sessions(in:)` reads the list, then waits for `releaseListing()` before returning it.
    func holdNextListing() { state.withLock { $0.holdsNextListing = true } }
    var isHoldingListing: Bool { state.withLock { $0.heldListing != nil } }
    func releaseListing() {
        state.withLock { state in
            state.heldListing?.resume()
            state.heldListing = nil
        }
    }

    func setHistoryDirectories(_ directories: [URL], for folder: URL) {
        state.withLock { $0.directories[folder.path] = directories }
    }

    func listings(of folder: URL) -> Int { state.withLock { $0.listings[folder.path] ?? 0 } }

    func availability() async -> EngineAvailability { .missing(cliName: "fake") }

    func open(_ request: SessionRequest) async throws -> any LiveSession {
        if state.withLock({ $0.failsOpens }) { throw OpenRefused() }
        let session = WorkspaceLiveSession(holdsClose: state.withLock { $0.holdsCloses },
                                           canUndo: descriptor.capabilities.canUndoFiles)
        state.withLock {
            $0.requests.append(request)
            $0.opened.append(session)
        }
        return session
    }

    func sessions(in folders: [URL]) async throws -> [SessionSummary] {
        let (listed, holds) = state.withLock { state in
            defer { state.holdsNextListing = false }
            for folder in folders { state.listings[folder.path, default: 0] += 1 }
            return (folders.flatMap { state.sessions[$0.path] ?? [] }, state.holdsNextListing)
        }
        if holds {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                state.withLock { $0.heldListing = waiter }
            }
        }
        return listed
    }

    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] {
        state.withLock { $0.history[sessionID] ?? [] }
    }

    func deleteSession(_ sessionID: String, in folder: URL) async throws {
        if state.withLock({ $0.holdsDeletes }) {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                state.withLock { $0.heldDelete = waiter }
            }
        }
        try state.withLock { state in
            state.unclosedAtDelete.append(state.opened.filter { $0.closeCalls == 0 }.count)
            state.deletions.append(Deletion(sessionID: sessionID, folder: folder))
            if let failure = state.deleteFailure { throw failure }
            guard state.sessions[folder.path]?.contains(where: { $0.id == sessionID }) == true else {
                throw DeleteFailure(message: "not found")
            }
            for key in state.sessions.keys {
                state.sessions[key]?.removeAll { $0.id == sessionID }
            }
        }
    }

    func historyDirectories(for folder: URL) -> [URL] {
        state.withLock { $0.directories[folder.path] ?? [] }
    }

    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { throw CocoaError(.fileNoSuchFile) }

    func catalog(in folder: URL) async throws -> EngineCatalog { .empty }
}

/// Each `sleep` waits until `resumeAll()`.
private final class ManualSleeper: Sendable {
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

@MainActor
final class WorkspaceTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let engine = WorkspaceEngine()
    private let folderA = URL(fileURLWithPath: "/tmp/shuttle-workspace/a b", isDirectory: true)
    private let folderB = URL(fileURLWithPath: "/tmp/shuttle-workspace/b", isDirectory: true)
    private let createdAt = Date(timeIntervalSince1970: 5000)
    private let sleeper = ManualSleeper()
    private let historyRoot = URL(fileURLWithPath: "/tmp/shuttle-workspace-history-\(UUID().uuidString)",
                                  isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func makeWorkspace() -> Workspace {
        let createdAt = createdAt
        let sleeper = sleeper
        return Workspace(engines: [engine], storage: storage, now: { createdAt },
                         sleep: { try await sleeper.sleep($0) })
    }

    private func newID() -> String { UUID().uuidString.lowercased() }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func titles(_ workspace: Workspace, _ project: Project) -> [String] {
        workspace.sessions[project.id]?.map(\.title) ?? []
    }

    private var usage: TurnUsage {
        TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0, durationMs: nil,
                  outcome: .completed)
    }

    @Test func projectsPersist() {
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let b = workspace.addProject(folderB)
        #expect(workspace.addProject(folderA) == a)
        #expect(workspace.addProject(URL(fileURLWithPath: "/tmp/shuttle-workspace/a b/")) == a)
        #expect(a.name == "a b")
        #expect(workspace.projects == [a, b])
        #expect(makeWorkspace().projects == [a, b])
    }

    @Test func selectionPersists() {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = SessionRef(engine: .fake, sessionID: newID(), projectID: project.id)
        workspace.selection = ref
        #expect(makeWorkspace().selection == ref)
    }

    @Test func selectionOfAGoneProjectIsCleared() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        workspace.selection = SessionRef(engine: .fake, sessionID: newID(), projectID: project.id)
        try await workspace.removeProject(project.id)
        #expect(workspace.selection == nil)
        #expect(workspace.projects.isEmpty)
        #expect(workspace.sessions[project.id] == nil)
        let reloaded = makeWorkspace()
        #expect(reloaded.projects.isEmpty)
        #expect(reloaded.selection == nil)
    }

    @Test func overrideWinsAndClears() async {
        let id = newID()
        engine.list(id, title: "Fix bug", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        #expect(titles(workspace, project) == ["Fix bug"])
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        workspace.rename(ref, to: "Release notes")
        #expect(titles(workspace, project) == ["Release notes"])
        let reloaded = makeWorkspace()
        await reloaded.refresh()
        #expect(titles(reloaded, project) == ["Release notes"])
        reloaded.rename(ref, to: "")
        #expect(titles(reloaded, project) == ["Fix bug"])
    }

    @Test func newSessionListedBeforeSaved() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        #expect(ref.sessionID == ref.sessionID.lowercased())
        #expect(UUID(uuidString: ref.sessionID) != nil)
        #expect(ref.projectID == project.id)
        let placeholder = SidebarSession(ref: ref, title: "New session", updatedAt: createdAt)
        #expect(workspace.sessions[project.id] == [placeholder])
        await waitUntil { !engine.requests.isEmpty }
        let request = try #require(engine.requests.first)
        #expect(request.newSessionID == ref.sessionID)
        #expect(request.resumeSessionID == nil)
        #expect(request.folder == project.folder)

        workspace.rename(ref, to: "Draft")
        #expect(titles(workspace, project) == ["Draft"])
        engine.list(ref.sessionID, title: "Saved", in: folderA)
        workspace.rename(ref, to: "")
        await workspace.refresh()
        #expect(titles(workspace, project) == ["Saved"])
        let controller = await workspace.controller(for: ref)
        #expect(controller.request.newSessionID == ref.sessionID)
        workspace.terminateAllNow()
    }

    @Test func sessionsAreNewestFirst() async {
        let (old, new) = (newID(), newID())
        engine.list(old, title: "Old", updatedAt: Date(timeIntervalSince1970: 100), in: folderA)
        engine.list(new, title: "New", updatedAt: Date(timeIntervalSince1970: 200), in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        #expect(titles(workspace, project) == ["New", "Old"])
        _ = workspace.newSession(in: project.id, engine: .fake)
        #expect(titles(workspace, project) == ["New session", "New", "Old"])
        workspace.terminateAllNow()
    }

    @Test func historyControllerDoesNotStart() async throws {
        let id = newID()
        let messageID = UUID()
        engine.list(id, title: "Earlier", in: folderA)
        engine.setHistory([
            .userMessage(UserMessage(id: messageID, text: "earlier")),
            .event(.turnStarted(.user)),
            .event(.assistantText(messageID: "m1", text: "reply")),
            .event(.turnFinished(usage)),
        ], of: id)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = try #require(workspace.sessions[project.id]?.first?.ref)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        #expect(controller.model.items == [.user(UserMessage(id: messageID, text: "earlier")), .assistant(id: "m1", text: "reply")])
        #expect(controller.model.sessionID == id)
        #expect(controller.canSend)
        #expect(engine.requests.isEmpty)
        #expect(await workspace.controller(for: ref) === controller)

        await controller.send("hi")
        #expect(engine.requests == [SessionRequest(folder: project.folder, resumeSessionID: id)])
        let session = try #require(engine.opened.first)
        #expect(session.sent == ["hi"])
        session.emit(.sessionStarted(id: id, model: nil))
        await waitUntil { controller.model.isLive }
        #expect(controller.model.items.first == .user(UserMessage(id: messageID, text: "earlier")))
        #expect(controller.model.items.count == 3)
        workspace.terminateAllNow()
    }

    @Test func deselectingDropsOnlyAnUnstartedController() async throws {
        let (first, second) = (newID(), newID())
        engine.list(first, title: "First", in: folderA)
        engine.list(second, title: "Second", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let refFirst = SessionRef(engine: .fake, sessionID: first, projectID: project.id)
        let refSecond = SessionRef(engine: .fake, sessionID: second, projectID: project.id)

        workspace.selection = refFirst
        let idle = await workspace.controller(for: refFirst)
        workspace.selection = refSecond
        #expect(!idle.canSend)
        let reloaded = await workspace.controller(for: refFirst)
        #expect(reloaded !== idle)

        workspace.selection = refFirst
        await reloaded.send("go")
        workspace.selection = refSecond
        #expect(await workspace.controller(for: refFirst) === reloaded)
        workspace.terminateAllNow()
        let session = try #require(engine.opened.first)
        #expect(session.terminateNowCalls == 1)
    }

    @Test func runningDotFollowsWork() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        #expect(!workspace.isRunning(ref))

        session.emit(.sessionStarted(id: ref.sessionID, model: nil))
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        #expect(workspace.isRunning(ref))

        let task = TaskSnapshot(id: "t1", kind: .command, description: "build", toolCallID: nil, startedAt: nil)
        session.emit(.taskStarted(task))
        session.emit(.turnFinished(usage))
        await waitUntil { !controller.model.isTurnRunning }
        #expect(workspace.isRunning(ref))

        session.emit(.taskFinished(id: "t1", status: .completed, outputFile: nil, summary: nil))
        await waitUntil { controller.model.tasks.first?.status == .completed }
        #expect(!workspace.isRunning(ref))
        #expect(!workspace.isRunning(SessionRef(engine: .fake, sessionID: newID(), projectID: project.id)))
        workspace.terminateAllNow()
    }

    @Test func deleteRefusesLiveSession() async throws {
        let id = newID()
        engine.list(id, title: "Shared", in: folderA)
        engine.list(id, title: "Shared", in: folderB)
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let b = workspace.addProject(folderB)
        await workspace.refresh()
        let refA = SessionRef(engine: .fake, sessionID: id, projectID: a.id)
        let refB = SessionRef(engine: .fake, sessionID: id, projectID: b.id)
        workspace.selection = refA
        let controller = await workspace.controller(for: refA)
        await controller.send("hi")
        let session = try #require(engine.opened.first)
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        #expect(!workspace.canDelete(refA))
        #expect(!workspace.canDelete(refB))
        await #expect(throws: SessionIsRunning.self) { try await workspace.delete(refA) }
        await #expect(throws: SessionIsRunning.self) { try await workspace.delete(refB) }
        #expect(engine.deletions.isEmpty)
        #expect(session.closeCalls == 0)
        #expect(controller.canSend)
        #expect(workspace.selection == refA)
        workspace.terminateAllNow()
    }

    @Test func deleteRefusesWhileAnApprovalWaits() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        session.emit(.approvalRequested(ApprovalRequest(
            id: "a1", toolCallID: nil, kind: .tool(name: "Tool", summary: "rm", detail: nil, sessionRule: nil, switchMode: nil))))
        await waitUntil { !controller.model.pendingApprovals.isEmpty }
        #expect(!workspace.isRunning(ref))
        #expect(!workspace.canDelete(ref))
        await #expect(throws: SessionIsRunning.self) { try await workspace.delete(ref) }
        #expect(session.closeCalls == 0)
        #expect(controller.canSend)
        workspace.terminateAllNow()
    }

    @Test func deleteClosesAnIdleStartedSessionFirst() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        session.emit(.turnStarted(.user))
        session.emit(.turnFinished(usage))
        await waitUntil { controller.model.turns.count == 1 && !controller.model.isTurnRunning }
        engine.list(ref.sessionID, title: "Saved", in: folderA)
        await workspace.refresh()
        // The turn's end lists too, and the later listing is the one that counts.
        await waitUntil { titles(workspace, project) == ["Saved"] }
        workspace.selection = ref
        #expect(workspace.canDelete(ref))

        try await workspace.delete(ref)
        #expect(session.closeCalls == 1)
        #expect(engine.unclosedAtDelete == [0])
        #expect(engine.deletions == [Deletion(sessionID: ref.sessionID, folder: project.folder)])
        #expect(!controller.canSend)
        #expect(workspace.sessions[project.id] == [])
        #expect(workspace.selection == nil)
    }

    @Test func quitReachesASessionStillClosingForADelete() async throws {
        engine.holdCloses()
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        _ = await workspace.controller(for: ref)
        let deleting = Task { try await workspace.delete(ref) }
        await waitUntil { session.isHoldingClose }

        workspace.terminateAllNow()
        #expect(session.terminateNowCalls == 1)
        try await deleting.value
        #expect(workspace.sessions[project.id] == [])
    }

    @Test func removingAProjectClosesItsIdleStartedSession() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        workspace.selection = ref
        #expect(workspace.canRemoveProject(project.id))

        try await workspace.removeProject(project.id)
        #expect(session.closeCalls == 1)
        #expect(!controller.canSend)
        #expect(workspace.projects.isEmpty)
        #expect(workspace.selection == nil)
        workspace.terminateAllNow()
        #expect(session.terminateNowCalls == 0)
    }

    @Test func removingAProjectRefusesWhileASessionRuns() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }
        #expect(!workspace.canRemoveProject(project.id))

        await #expect(throws: SessionIsRunning.self) { try await workspace.removeProject(project.id) }
        #expect(workspace.projects == [project])
        #expect(session.closeCalls == 0)
        #expect(controller.canSend)
        workspace.terminateAllNow()
    }

    @Test func aSentMessageCountsUntilTheAgentTakesItUp() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        await controller.send("hi")
        await waitUntil { session.sent == ["hi"] }
        #expect(!workspace.canDelete(ref))
        #expect(!workspace.canRemoveProject(project.id))
        await #expect(throws: SessionIsRunning.self) { try await workspace.delete(ref) }
        await #expect(throws: SessionIsRunning.self) { try await workspace.removeProject(project.id) }
        #expect(session.closeCalls == 0)

        guard case .user(let message) = try #require(controller.model.items.last) else {
            Issue.record("no user message")
            return
        }
        let messageID = message.id
        session.emit(.userMessage(id: messageID, delivery: .started))
        session.emit(.turnStarted(.user))
        session.emit(.turnFinished(usage))
        await waitUntil { controller.model.turns.count == 1 && !controller.model.isTurnRunning }
        #expect(workspace.canDelete(ref))
        #expect(workspace.canRemoveProject(project.id))
        workspace.terminateAllNow()
    }

    @Test func aMessageThatOpenedTheSessionCountsAfterTheOpen() async throws {
        let id = newID()
        engine.list(id, title: "Saved", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.send("hi")
        let session = try #require(engine.opened.first)
        await waitUntil { session.sent == ["hi"] }
        #expect(!workspace.canDelete(ref))

        session.emit(.turnStarted(.user))
        session.emit(.turnFinished(usage))
        await waitUntil { controller.model.turns.count == 1 && !controller.model.isTurnRunning }
        #expect(workspace.canDelete(ref))
        workspace.terminateAllNow()
    }

    @Test func aSessionEndingClearsItsUnansweredMessages() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        await controller.send("hi")
        #expect(!workspace.canDelete(ref))
        session.emit(.ended(exitCode: 1))
        await waitUntil { controller.model.hasEnded }
        #expect(workspace.canDelete(ref))
    }

    @Test func aDeleteInProgressIsReported() async throws {
        let id = newID()
        engine.list(id, title: "Doomed", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        #expect(!workspace.isDeleting(ref))
        engine.holdDeletes()
        let deleting = Task { try await workspace.delete(ref) }
        await waitUntil { engine.isHoldingDelete }
        #expect(workspace.isDeleting(ref))
        #expect(!workspace.canDelete(ref))
        engine.releaseDelete()
        try await deleting.value
        #expect(!workspace.isDeleting(ref))
    }

    @Test func deleteRemovesEverything() async throws {
        let (id, other) = (newID(), newID())
        engine.list(id, title: "Doomed", in: folderA)
        engine.list(other, title: "Kept", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        workspace.rename(ref, to: "Renamed")
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)

        try await workspace.delete(ref)
        #expect(engine.deletions == [Deletion(sessionID: id, folder: project.folder)])
        #expect(workspace.selection == nil)
        #expect(titles(workspace, project) == ["Kept"])
        #expect(!controller.canSend)
        #expect(engine.requests.isEmpty)

        engine.list(id, title: "Doomed", in: folderA)
        let reloaded = makeWorkspace()
        await reloaded.refresh()
        #expect(Set(titles(reloaded, project)) == ["Doomed", "Kept"])
        #expect(reloaded.selection == nil)
    }

    // MARK: - Notification clicks

    @Test func notifiedSessionDeletedSinceIsNotSelected() async throws {
        let id = newID()
        engine.list(id, title: "Doomed", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        try await workspace.delete(ref)

        workspace.selectNotified(ref)

        #expect(workspace.selection == nil)
        #expect(workspace.hostedController(for: ref) == nil)
    }

    @Test func notifiedSessionMissingAtLaunchIsNotSelected() async throws {
        let project = makeWorkspace().addProject(folderA)
        let ref = SessionRef(engine: .fake, sessionID: newID(), projectID: project.id)
        let workspace = makeWorkspace()

        workspace.selectNotified(ref)
        await workspace.refresh()

        #expect(workspace.selection == nil)
        #expect(workspace.hostedController(for: ref) == nil)
    }

    @Test func notifiedSessionAtLaunchIsSelectedOnceListed() async throws {
        let id = newID()
        engine.list(id, title: "Kept", in: folderA)
        let project = makeWorkspace().addProject(folderA)
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        let workspace = makeWorkspace()
        engine.holdNextListing()
        let refreshing = Task { await workspace.refresh() }
        await waitUntil { engine.isHoldingListing }

        workspace.selectNotified(ref)
        engine.releaseListing()
        await refreshing.value

        #expect(workspace.selection == ref)
    }

    @Test func notifiedSessionWinsOverARestoredSelectionThatIsGone() async throws {
        let id = newID()
        engine.list(id, title: "Kept", in: folderA)
        let earlier = makeWorkspace()
        let project = earlier.addProject(folderA)
        earlier.selection = SessionRef(engine: .fake, sessionID: newID(), projectID: project.id)
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        let workspace = makeWorkspace()
        engine.holdNextListing()
        let refreshing = Task { await workspace.refresh() }
        await waitUntil { engine.isHoldingListing }

        workspace.selectNotified(ref)
        engine.releaseListing()
        await refreshing.value

        #expect(workspace.selection == ref)
    }

    @Test func notifiedLiveSessionNotYetListedIsSelected() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = nil

        workspace.selectNotified(ref)

        #expect(workspace.selection == ref)
    }

    @Test func deleteAllowsASessionWhoseProcessEnded() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        session.emit(.ended(exitCode: 1))
        await waitUntil { controller.model.hasEnded }
        engine.list(ref.sessionID, title: "Saved", in: folderA)
        await workspace.refresh()
        try await workspace.delete(ref)
        #expect(engine.deletions == [Deletion(sessionID: ref.sessionID, folder: project.folder)])
        #expect(workspace.sessions[project.id] == [])
    }

    @Test func aSessionBeingDeletedCannotBeStarted() async throws {
        let id = newID()
        engine.list(id, title: "Doomed", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        workspace.selection = ref
        engine.holdDeletes()
        let deleting = Task { try await workspace.delete(ref) }
        await waitUntil { engine.isHoldingDelete }

        let controller = await workspace.controller(for: ref)
        await controller.send("hi")
        #expect(engine.requests.isEmpty)
        #expect(!controller.canSend)

        engine.releaseDelete()
        try await deleting.value
        #expect(engine.deletions == [Deletion(sessionID: id, folder: project.folder)])
        #expect(engine.requests.isEmpty)
        #expect(titles(workspace, project).isEmpty)
    }

    @Test func anOlderRefreshNeverOverwritesANewerOne() async {
        let (old, fresh) = (newID(), newID())
        engine.list(old, title: "Old", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        engine.holdNextListing()
        let stale = Task { await workspace.refresh() }
        await waitUntil { engine.isHoldingListing }

        engine.unlist(old)
        engine.list(fresh, title: "Fresh", in: folderA)
        await workspace.refresh()
        #expect(titles(workspace, project) == ["Fresh"])
        engine.releaseListing()
        await stale.value
        #expect(titles(workspace, project) == ["Fresh"])
    }

    @Test func deletingAnUnsavedSessionOnlyForgetsIt() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        workspace.rename(ref, to: "Draft")
        workspace.selection = ref
        session.emit(.ended(exitCode: 0))
        await waitUntil { controller.model.hasEnded }
        try await workspace.delete(ref)
        #expect(engine.deletions.isEmpty)
        #expect(workspace.sessions[project.id] == [])
        #expect(workspace.selection == nil)
    }

    @Test func savedHistoryIsKnownPerSession() async throws {
        let listed = newID()
        engine.list(listed, title: "Saved", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        #expect(workspace.hasSavedHistory(SessionRef(engine: .fake, sessionID: listed, projectID: project.id)))

        let fresh = workspace.newSession(in: project.id, engine: .fake)
        #expect(!workspace.hasSavedHistory(fresh))
        let controller = await workspace.controller(for: fresh)
        await controller.send("hi")
        #expect(workspace.hasSavedHistory(fresh))
        workspace.terminateAllNow()
    }

    @Test func rowIDsAreUniqueAcrossProjectsAndPlaceholders() async throws {
        let shared = newID()
        engine.list(shared, title: "Shared", in: folderA)
        engine.list(shared, title: "Shared", in: folderB)
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let b = workspace.addProject(folderB)
        await workspace.refresh()
        let fresh = workspace.newSession(in: a.id, engine: .fake)
        var rows = workspace.projects.flatMap { workspace.sessions[$0.id] ?? [] }
        #expect(rows.count == 3)
        #expect(Set(rows.map(\.id)).count == rows.count)

        engine.list(fresh.sessionID, title: "Now saved", in: folderA)
        await workspace.refresh()
        rows = workspace.projects.flatMap { workspace.sessions[$0.id] ?? [] }
        #expect(rows.filter { $0.ref == fresh }.map(\.title) == ["Now saved"])
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(workspace.sessions[b.id]?.map(\.ref.sessionID) == [shared])
        workspace.terminateAllNow()
    }

    @Test func undoneRepliesSurviveAReloadUntilDeleted() async throws {
        let undoEngine = WorkspaceEngine(canUndoFiles: true)
        let (id, first, second, untouched) = (newID(), UUID(), UUID(), UUID())
        undoEngine.list(id, title: "Edits", in: folderA)
        undoEngine.setHistory(Self.editTurn(first, "/p/a") + Self.editTurn(second, "/p/b")
                                  + Self.editTurn(untouched, nil), of: id)
        let reload = { Workspace(engines: [undoEngine], storage: self.storage) }
        let workspace = reload()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(await controller.undo(plan) == .restored)
        #expect(controller.model.turns.map(\.isUndone) == [true, true, false])
        workspace.terminateAllNow()

        let reloaded = reload()
        await reloaded.refresh()
        let fromHistory = await reloaded.controller(for: ref)
        #expect(fromHistory.model.turns.map(\.isUndone) == [true, true, false])
        #expect(fromHistory.undoAvailability(turnID: "turn-1") == .undone)
        await fromHistory.start()
        #expect(undoEngine.requests.last?.undoneMessageIDs == [first, second])

        for copy in [reloaded.newSession(like: ref), try #require(reloaded.changeFolder(of: ref, to: folderB).ref)] {
            let fresh = await reloaded.controller(for: copy)
            await fresh.startOrWaitForOpen()
            let request = undoEngine.requests.first { $0.newSessionID == copy.sessionID }
            #expect(request?.undoneMessageIDs == [])
            #expect(fresh.request.undoneMessageIDs.isEmpty)
        }

        try await reloaded.delete(ref)
        undoEngine.list(id, title: "Edits", in: folderA)
        let afterDelete = reload()
        await afterDelete.refresh()
        #expect(await afterDelete.controller(for: ref).model.turns.map(\.isUndone) == [false, false, false])
    }

    private static func editTurn(_ messageID: UUID, _ path: String?) -> [HistoryEntry] {
        var events: [EngineEvent] = [.turnStarted(.user), .userMessage(id: messageID, delivery: .started)]
        if let path {
            let call = ToolCall(id: "edit-\(messageID)", name: "Edit", kind: .edit, summary: path, filePath: path)
            let change = FileChange(path: path, isNewFile: false, hunks: [])
            events += [.toolCall(call), .toolResult(ToolResult(toolCallID: call.id, isError: false, fileChange: change))]
        }
        return [.userMessage(UserMessage(id: messageID, text: "edit"))] + events.map(HistoryEntry.event)
    }

    @Test func failedDeleteKeepsTheSession() async throws {
        let id = newID()
        engine.list(id, title: "Kept", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        workspace.rename(ref, to: "Renamed")
        workspace.selection = ref
        _ = await workspace.controller(for: ref)
        engine.failDeletes(DeleteFailure(message: "Trash refused"))
        await #expect(throws: DeleteFailure(message: "Trash refused")) { try await workspace.delete(ref) }
        #expect(titles(workspace, project) == ["Renamed"])
        #expect(workspace.selection == ref)
        let reloaded = await workspace.controller(for: ref)
        #expect(reloaded.canSend)
    }

    @Test func anEndedSessionIsReopenedFromHistory() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let ended = await workspace.controller(for: ref)
        session.emit(.ended(exitCode: 1))
        await waitUntil { ended.model.hasEnded }
        #expect(await workspace.controller(for: ref) === ended)

        let messageID = UUID()
        engine.list(ref.sessionID, title: "Saved", in: folderA)
        engine.setHistory([.userMessage(UserMessage(id: messageID, text: "saved"))], of: ref.sessionID)
        await workspace.refresh()
        let resumed = await workspace.controller(for: ref)
        #expect(resumed !== ended)
        #expect(resumed.canSend)
        #expect(resumed.model.items == [.user(UserMessage(id: messageID, text: "saved"))])
        #expect(resumed.request.resumeSessionID == ref.sessionID)
        #expect(engine.requests.count == 1)
        #expect(titles(workspace, project) == ["Saved"])
    }

    @Test func aSharedSessionRunsInTheSelectedProjectsFolder() async throws {
        let (shared, earlier) = (newID(), UUID())
        engine.list(shared, title: "Shared", in: folderA)
        engine.list(shared, title: "Shared", in: folderB)
        engine.setHistory([.userMessage(UserMessage(id: earlier, text: "earlier"))], of: shared)
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let b = workspace.addProject(folderB)
        await workspace.refresh()
        let refA = SessionRef(engine: .fake, sessionID: shared, projectID: a.id)
        let refB = SessionRef(engine: .fake, sessionID: shared, projectID: b.id)
        workspace.selection = refA
        #expect(await workspace.controller(for: refA).request.folder == a.folder)
        workspace.selection = refB
        let underB = await workspace.controller(for: refB)
        #expect(underB.request.folder == b.folder)

        await underB.send("hi")
        #expect(engine.requests.map(\.folder) == [b.folder])
        workspace.selection = refA
        let underA = await workspace.controller(for: refA)
        #expect(underA.request.folder == a.folder)
        #expect(!underA.canSend)
        #expect(underA.model.lastError == "This session is open in b. Continue it there.")
        #expect(underA.model.items.first == .user(UserMessage(id: earlier, text: "earlier")))
        await underA.send("elsewhere")
        #expect(engine.requests.count == 1)
        #expect(await workspace.controller(for: refB) === underB)
        workspace.terminateAllNow()
    }

    @Test func unsentMessagesSurviveSwitchingSessions() async throws {
        let (first, second) = (newID(), newID())
        engine.list(first, title: "First", in: folderA)
        engine.list(second, title: "Second", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let refFirst = SessionRef(engine: .fake, sessionID: first, projectID: project.id)
        let refSecond = SessionRef(engine: .fake, sessionID: second, projectID: project.id)
        workspace.selection = refFirst
        let controller = await workspace.controller(for: refFirst)
        engine.failOpens(true)
        await controller.send("hi")
        #expect(controller.model.lastError == "The agent could not start.")

        workspace.selection = refSecond
        workspace.selection = refFirst
        let again = await workspace.controller(for: refFirst)
        #expect(again === controller)
        #expect(again.canSend)
        #expect(again.model.lastError == "The agent could not start.")
        engine.failOpens(false)
        await again.send("retry")
        let session = try #require(engine.opened.first)
        await waitUntil { session.sent.count == 2 }
        #expect(session.sent == ["hi", "retry"])
        workspace.terminateAllNow()
    }

    @Test func aRestoredSelectionWithoutASessionIsCleared() async throws {
        let kept = newID()
        engine.list(kept, title: "Kept", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let unsaved = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = unsaved
        workspace.terminateAllNow()

        let relaunched = makeWorkspace()
        #expect(relaunched.selection == unsaved)
        _ = await relaunched.controller(for: unsaved)
        await relaunched.refresh()
        #expect(relaunched.selection == nil)

        let listed = SessionRef(engine: .fake, sessionID: kept, projectID: project.id)
        relaunched.selection = listed
        let again = makeWorkspace()
        await again.refresh()
        #expect(again.selection == listed)
        let fresh = again.newSession(in: project.id, engine: .fake)
        again.selection = fresh
        await again.refresh()
        #expect(again.selection == fresh)
        again.terminateAllNow()
    }

    @Test func aSessionFinishingInTheBackgroundRefreshesTheList() async throws {
        let other = newID()
        engine.list(other, title: "Other", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = ref
        await waitUntil { !engine.opened.isEmpty }
        let session = try #require(engine.opened.first)
        let controller = await workspace.controller(for: ref)
        session.emit(.sessionStarted(id: ref.sessionID, model: nil))
        session.emit(.turnStarted(.user))
        await waitUntil { controller.model.isTurnRunning }

        workspace.selection = SessionRef(engine: .fake, sessionID: other, projectID: project.id)
        engine.list(ref.sessionID, title: "Saved", in: folderA)
        session.emit(.turnFinished(usage))
        await waitUntil { titles(workspace, project).contains("Saved") }
        #expect(titles(workspace, project).sorted() == ["Other", "Saved"])
        workspace.terminateAllNow()
    }

    @Test func searchNeedsEveryTerm() async {
        engine.list(newID(), title: "Fix sidebar bug", in: folderA)
        engine.list(newID(), title: "Sidebar search", in: folderA)
        engine.list(newID(), title: "Other", in: folderB)
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        _ = workspace.addProject(folderB)
        await workspace.refresh()
        let found = workspace.filtered("side bug")
        #expect(found.keys.sorted() == [a.id])
        #expect(found[a.id]?.map(\.title) == ["Fix sidebar bug"])
        #expect(workspace.filtered("SIDEBAR")[a.id]?.count == 2)
        #expect(workspace.filtered("") == workspace.sessions)
        #expect(workspace.filtered("  ") == workspace.sessions)
        #expect(workspace.filtered("nothing").isEmpty)
    }

    @Test func unreadableStoreStartsEmpty() throws {
        let file = storage.appending(path: "workspace.json")
        let setAside = storage.appending(path: "workspace.json.unreadable")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        try Data("older".utf8).write(to: setAside)

        let workspace = makeWorkspace()
        #expect(workspace.projects.isEmpty)
        #expect(workspace.selection == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try Data(contentsOf: setAside) == Data("not json".utf8))

        let project = workspace.addProject(folderA)
        #expect(makeWorkspace().projects == [project])
        #expect(try Data(contentsOf: setAside) == Data("not json".utf8))
    }

    @Test(arguments: [#""aliases": ["odd"]"#, #""aliases": {"a": 7}"#, #""lastUsedEngine": 7"#])
    func wrongTypedAliasesOrEngineKeepTheRest(field: String) throws {
        let project = makeWorkspace().addProject(folderA)
        let file = storage.appending(path: "workspace.json")
        var saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let odd = try #require(try JSONSerialization.jsonObject(with: Data("{\(field)}".utf8)) as? [String: Any])
        saved.merge(odd) { $1 }
        try JSONSerialization.data(withJSONObject: saved).write(to: file)

        #expect(makeWorkspace().projects == [project])
        #expect(!FileManager.default.fileExists(atPath: file.path + ".unreadable"))
    }

    @Test func missingStoreIsNotSetAside() {
        let workspace = makeWorkspace()
        #expect(workspace.projects.isEmpty)
        let setAside = storage.appending(path: "workspace.json.unreadable")
        #expect(!FileManager.default.fileExists(atPath: setAside.path))
    }
    // MARK: - Catalog, settings and folders

    private let folderC = URL(fileURLWithPath: "/tmp/shuttle-workspace/c", isDirectory: true)

    private static let reportedCatalog = EngineCatalog(
        current: [ModelOption(id: "opus", displayName: "Opus 5.5", summary: nil, resolvedID: "claude-opus-5-5",
                              effortLevels: ["high"], supportsFast: true, isRecommended: true)],
        more: [],
        commands: [SlashCommand(name: "context", summary: "Show context", argumentHint: nil, aliases: [],
                                isAvailable: true),
                   SlashCommand(name: "wipe", summary: "Start over", argumentHint: nil, aliases: [],
                                isAvailable: true, action: .newSession)])

    @Test func commandsSavedWithoutActionsTakeTheBundledOnes() throws {
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        let json = #"{"fake":{"commands":{"/tmp/shuttle-workspace/a b":[{"name":"wipe"},{"name":"context"}]}}}"#
        try Data(json.utf8).write(to: storage.appending(path: "catalog.json"))
        let bundled = EngineCatalog(current: [], more: [], commands: [
            SlashCommand(name: "wipe", summary: "", argumentHint: nil, aliases: [], isAvailable: true,
                         action: .newSession),
        ])
        let workspace = Workspace(engines: [WorkspaceEngine(bundledCatalog: bundled)], storage: storage)
        let commands = workspace.catalog(for: .fake, folder: folderA).commands
        #expect(commands.map(\.name) == ["wipe", "context"])
        #expect(commands.map(\.action) == [.newSession, nil])
    }

    @Test func catalogPersistsAcrossLaunch() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        #expect(workspace.catalogs[.fake] == .empty)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        try #require(engine.opened.first).emit(.catalog(Self.reportedCatalog))
        await waitUntil { workspace.catalogs[.fake]?.current == Self.reportedCatalog.current }
        let modelsOnly = EngineCatalog(current: Self.reportedCatalog.current, more: [], commands: [])
        #expect(workspace.catalogs[.fake] == modelsOnly)
        #expect(workspace.catalog(for: .fake, folder: folderA) == Self.reportedCatalog)
        #expect(workspace.catalog(for: .fake, folder: folderB) == modelsOnly)
        workspace.terminateAllNow()

        let reloaded = makeWorkspace()
        #expect(reloaded.catalogs[.fake] == modelsOnly)
        #expect(reloaded.catalog(for: .fake, folder: URL(fileURLWithPath: "/tmp/shuttle-workspace/a b"))
                == Self.reportedCatalog)
        #expect(reloaded.catalog(for: .fake, folder: folderB) == modelsOnly)
        let controller = await reloaded.controller(for: ref)
        #expect(controller.model.catalog == Self.reportedCatalog)
        let other = reloaded.addProject(folderB)
        let fresh = reloaded.newSession(in: other.id, engine: .fake)
        #expect(await reloaded.controller(for: fresh).model.catalog == modelsOnly)
        reloaded.terminateAllNow()
    }

    @Test func settingsSurviveRelaunch() async throws {
        let id = newID()
        engine.list(id, title: "Saved", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        let controller = await workspace.controller(for: ref)
        await controller.setModel("sonnet")
        await controller.addExtraFolder(folderB)
        #expect(engine.requests.isEmpty)
        let fresh = workspace.newSession(in: project.id, engine: .fake)
        let freshController = await workspace.controller(for: fresh)
        await freshController.startOrWaitForOpen()
        await freshController.setPermissionMode("auto")
        await freshController.send("hi")

        let reloaded = makeWorkspace()
        let again = await reloaded.controller(for: ref)
        #expect(again.request.resumeSessionID == id)
        #expect(again.request.model == "sonnet")
        #expect(again.request.extraFolders == [folderB])
        #expect(again.model.model == "sonnet")
        #expect(again.model.extraFolders == [folderB])
        await again.send("hello")
        let resumed = try #require(engine.requests.last)
        #expect(resumed.resumeSessionID == id)
        #expect(resumed.model == "sonnet")
        #expect(resumed.extraFolders == [folderB])
        #expect(await reloaded.controller(for: fresh).request.permissionMode == "auto")
        workspace.terminateAllNow()
        reloaded.terminateAllNow()
    }

    @Test func deleteForgetsTheSessionSettings() async throws {
        let id = newID()
        engine.list(id, title: "Saved", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        await workspace.controller(for: ref).setModel("sonnet")
        try await workspace.delete(ref)
        engine.list(id, title: "Saved", in: folderA)
        #expect(await makeWorkspace().controller(for: ref).request.model == nil)
    }

    @Test func changeFolderBeforeFirstMessageDropsEmptySession() async throws {
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let old = workspace.newSession(in: a.id, engine: .fake)
        workspace.selection = old
        let oldController = await workspace.controller(for: old)
        await oldController.startOrWaitForOpen()
        await oldController.setPermissionMode("plan")
        await oldController.setModel("haiku")
        await oldController.addExtraFolder(folderB)
        await oldController.addExtraFolder(folderC)
        workspace.rename(old, to: "Draft")

        let new = try #require(workspace.changeFolder(of: old, to: folderB).ref)
        let b = try #require(workspace.projects.first { $0.folder == folderB.standardizedFileURL })
        #expect(new.projectID == b.id)
        #expect(new.sessionID != old.sessionID)
        #expect(workspace.selection == new)
        #expect(workspace.sessions[a.id] == [])
        #expect(workspace.sessions[b.id]?.map(\.ref) == [new])
        #expect(workspace.recentFolders == [b.folder])
        let request = await workspace.controller(for: new).request
        #expect(request.folder == b.folder)
        #expect(request.newSessionID == new.sessionID)
        #expect(request.model == "haiku")
        #expect(request.permissionMode == "plan")
        #expect(request.extraFolders == [folderC])
        await waitUntil { engine.opened.first?.closeCalls == 1 }
        #expect(engine.opened.first?.closeCalls == 1)
        #expect(!workspace.hasSavedHistory(old))
        workspace.terminateAllNow()
    }

    @Test func changeFolderAfterMessagesKeepsOldSession() async throws {
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let old = workspace.newSession(in: a.id, engine: .fake)
        workspace.selection = old
        await workspace.controller(for: old).send("hi")
        await waitUntil { engine.opened.first?.sent == ["hi"] }
        #expect(workspace.recentFolders == [a.folder])

        let new = try #require(workspace.changeFolder(of: old, to: folderB).ref)
        #expect(workspace.sessions[a.id]?.map(\.ref) == [old])
        #expect(workspace.selection == new)
        #expect(new.projectID != a.id)
        #expect(engine.opened.first?.closeCalls == 0)
        #expect(workspace.recentFolders == [folderB.standardizedFileURL, a.folder])
        #expect(workspace.changeFolder(of: new, to: folderB) == .refused("This session is already in b."))
        workspace.terminateAllNow()
    }

    @Test func changeFolderListsTheNewProjectsSessions() async throws {
        let earlier = newID()
        engine.list(earlier, title: "Earlier", in: folderB)
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let old = workspace.newSession(in: a.id, engine: .fake)
        workspace.selection = old
        let new = try #require(workspace.changeFolder(of: old, to: folderB).ref)
        await waitUntil { workspace.sessions[new.projectID]?.count == 2 }
        #expect(Set(workspace.sessions[new.projectID]?.map(\.ref.sessionID) ?? []) == [new.sessionID, earlier])
        workspace.terminateAllNow()
    }

    @Test func clearAndChangeFolderCopyTheModelHistoryShows() async throws {
        let id = newID()
        engine.list(id, title: "Saved", in: folderA)
        engine.setHistory([.event(.sessionStarted(id: id, model: "claude-sonnet-5-5"))], of: id)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        #expect(controller.model.model == "claude-sonnet-5-5")
        #expect(controller.request.model == nil)

        let cleared = workspace.newSession(like: ref)
        await waitUntil { engine.requests.count == 1 }
        #expect(engine.requests.last?.newSessionID == cleared.sessionID)
        #expect(engine.requests.last?.model == "claude-sonnet-5-5")

        let moved = try #require(workspace.changeFolder(of: ref, to: folderB).ref)
        await waitUntil { engine.requests.count == 2 }
        #expect(engine.requests.last?.newSessionID == moved.sessionID)
        #expect(engine.requests.last?.model == "claude-sonnet-5-5")
        #expect(controller.request.model == nil)
        workspace.terminateAllNow()
    }

    @Test func recentFoldersAreNewestFirstCappedAtEight() {
        let workspace = makeWorkspace()
        let folders = (0..<10).map { URL(fileURLWithPath: "/tmp/shuttle-recent/\($0)", isDirectory: true) }
        for folder in folders { workspace.noteFolderUsed(folder) }
        workspace.noteFolderUsed(folders[5])
        workspace.noteFolderUsed(URL(fileURLWithPath: "/tmp/shuttle-recent/3"))
        let expected = [3, 5, 9, 8, 7, 6, 4, 2].map { folders[$0] }
        #expect(workspace.recentFolders.map(FolderPath.key) == expected.map(FolderPath.key))
        #expect(makeWorkspace().recentFolders == workspace.recentFolders)
    }

    @Test func newSessionLikeCopiesSettings() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let old = workspace.newSession(in: project.id, engine: .fake)
        let controller = await workspace.controller(for: old)
        await controller.startOrWaitForOpen()
        await controller.setPermissionMode("auto")
        await controller.setModel("sonnet")
        await controller.setEffort("low")
        await controller.setFastMode(true)
        await controller.addExtraFolder(folderB)

        let new = workspace.newSession(like: old)
        #expect(new.projectID == project.id)
        #expect(new.sessionID != old.sessionID)
        await waitUntil { engine.requests.count == 2 }
        let request = try #require(engine.requests.last)
        #expect(request.newSessionID == new.sessionID)
        #expect(request.resumeSessionID == nil)
        #expect(request.folder == project.folder)
        #expect(request.model == "sonnet")
        #expect(request.effort == "low")
        #expect(request.permissionMode == "auto")
        #expect(request.fastMode == true)
        #expect(request.extraFolders == [folderB])
        workspace.terminateAllNow()
    }
    @Test func reportedModeSurvivesRelaunch() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.opened.isEmpty }
        let controller = await workspace.controller(for: ref)
        let session = try #require(engine.opened.first)
        session.emit(.permissionModeChanged("default"))
        session.emit(.permissionModeChanged("acceptEdits"))
        await waitUntil { controller.request.permissionMode == "acceptEdits" }
        #expect(controller.request.permissionMode == "acceptEdits")
        #expect(await makeWorkspace().controller(for: ref).request.permissionMode == "acceptEdits")
        workspace.terminateAllNow()
    }

    @Test func firstReportsOfAnOpenAreNotPinned() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        let session = try #require(engine.opened.first)
        session.emit(.modelChanged("config-model"))
        session.emit(.effortChanged("xhigh"))
        session.emit(.permissionModeChanged("bypassPermissions"))
        await waitUntil { controller.model.permissionMode == "bypassPermissions" }
        #expect(controller.model.model == "config-model")
        #expect(controller.model.effort == "xhigh")
        #expect(controller.request.model == nil)
        #expect(controller.request.effort == nil)
        #expect(controller.request.permissionMode == nil)
        let saved = await makeWorkspace().controller(for: ref).request
        #expect(saved.model == nil)
        #expect(saved.effort == nil)
        #expect(saved.permissionMode == nil)

        _ = workspace.newSession(like: ref)
        await waitUntil { engine.requests.count == 2 }
        _ = workspace.changeFolder(of: ref, to: folderB)
        await waitUntil { engine.requests.count == 3 }
        for request in engine.requests.dropFirst() {
            #expect(request.model == nil)
            #expect(request.effort == nil)
            #expect(request.permissionMode == nil)
        }
        workspace.terminateAllNow()
    }

    @Test func configModeReportedDuringTheFirstTurnIsNotCarried() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        await controller.send("hi")
        let session = try #require(engine.opened.first)
        session.emit(.turnStarted(.user))
        session.emit(.permissionModeChanged("plan"))
        session.emit(.turnFinished(usage))
        await waitUntil { controller.model.permissionMode == "plan" && !controller.isBusy }
        #expect(controller.request.permissionMode == nil)

        let moved = try #require(workspace.changeFolder(of: ref, to: folderB).ref)
        await waitUntil { engine.requests.count == 2 }
        #expect(engine.requests.last?.newSessionID == moved.sessionID)
        #expect(engine.requests.last?.permissionMode == nil)
        workspace.terminateAllNow()
    }

    @Test func configReportedAfterASendOpenedTheSessionIsNotSaved() async throws {
        let id = newID()
        engine.list(id, title: "Saved", in: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.send("hi")
        let session = try #require(engine.opened.first)
        session.emit(.turnStarted(.user))
        session.emit(.permissionModeChanged("plan"))
        session.emit(.modelChanged("config-model"))
        session.emit(.effortChanged("xhigh"))
        session.emit(.turnFinished(usage))
        await waitUntil { controller.model.effort == "xhigh" && !controller.isBusy }
        #expect(controller.request.model == nil)
        #expect(controller.request.effort == nil)
        #expect(controller.request.permissionMode == nil)
        let saved = await makeWorkspace().controller(for: ref).request
        #expect(saved.model == nil)
        #expect(saved.effort == nil)
        #expect(saved.permissionMode == nil)

        let cleared = workspace.newSession(like: ref)
        await waitUntil { engine.requests.count == 2 }
        let request = try #require(engine.requests.last)
        #expect(request.newSessionID == cleared.sessionID)
        #expect(request.model == nil)
        #expect(request.effort == nil)
        #expect(request.permissionMode == nil)
        workspace.terminateAllNow()
    }

    @Test func aChangedModePersistsAndReopens() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        await controller.send("plan it")
        let session = try #require(engine.opened.first)
        session.emit(.permissionModeChanged("plan"))
        session.emit(.turnStarted(.user))
        session.emit(.permissionModeChanged("acceptEdits"))
        session.emit(.turnFinished(usage))
        await waitUntil { controller.request.permissionMode == "acceptEdits" && !controller.isBusy }
        #expect(controller.request.permissionMode == "acceptEdits")
        #expect(await makeWorkspace().controller(for: ref).request.permissionMode == "acceptEdits")
        #expect(await controller.suspend())
        await controller.start()
        await waitUntil { engine.requests.count == 2 }
        #expect(engine.requests.last?.permissionMode == "acceptEdits")
        workspace.terminateAllNow()
    }

    @Test func aRepeatedReportChangesNothing() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        var changes = 0
        let saving = controller.onRequestChanged
        controller.onRequestChanged = { request in
            changes += 1
            saving?(request)
        }
        let session = try #require(engine.opened.first)
        session.emit(.permissionModeChanged("plan"))
        session.emit(.turnStarted(.user))
        session.emit(.permissionModeChanged("plan"))
        session.emit(.modelChanged("config-model"))
        session.emit(.modelChanged("config-model"))
        await waitUntil { controller.model.model == "config-model" }
        #expect(changes == 0)
        #expect(controller.request.permissionMode == nil)
        #expect(controller.request.model == nil)
        #expect(await makeWorkspace().controller(for: ref).request.permissionMode == nil)
        workspace.terminateAllNow()
    }

    @Test func pickPersistsOverTheFirstReport() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        await controller.setModel("picked")
        try #require(engine.opened.first).emit(.modelChanged("picked-resolved"))
        await waitUntil { controller.model.model == "picked-resolved" }
        #expect(controller.request.model == "picked")
        #expect(await makeWorkspace().controller(for: ref).request.model == "picked")
        workspace.terminateAllNow()
    }

    @Test func reopenResetsTheBaselines() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        await controller.send("go")
        let first = try #require(engine.opened.first)
        first.emit(.permissionModeChanged("default"))
        first.emit(.turnStarted(.user))
        first.emit(.permissionModeChanged("acceptEdits"))
        first.emit(.turnFinished(usage))
        await waitUntil { controller.request.permissionMode == "acceptEdits" && !controller.isBusy }
        #expect(await controller.suspend())
        await controller.start()
        await waitUntil { engine.opened.count == 2 }
        let second = engine.opened[1]
        second.emit(.permissionModeChanged("default"))
        second.emit(.modelChanged("config-model"))
        await waitUntil { controller.model.model == "config-model" }
        #expect(controller.model.permissionMode == "default")
        #expect(controller.request.permissionMode == "acceptEdits")
        #expect(controller.request.model == nil)
        second.emit(.permissionModeChanged("plan"))
        await waitUntil { controller.request.permissionMode == "plan" }
        #expect(controller.request.permissionMode == "plan")
        workspace.terminateAllNow()
    }

    @Test func foldersMatchHoweverTheURLWasMade() {
        let workspace = makeWorkspace()
        let picked = workspace.addProject(URL(fileURLWithPath: "/tmp/shuttle-workspace/missing", isDirectory: true))
        let dropped = workspace.addProject(URL(fileURLWithPath: "/tmp/shuttle-workspace/missing"))
        let dotted = workspace.addProject(URL(fileURLWithPath: "/tmp/shuttle-workspace/./missing/"))
        #expect(dropped == picked)
        #expect(dotted == picked)
        #expect(workspace.projects == [picked])
    }

    @Test func aForgottenSessionGetsNoLateSettings() async throws {
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let old = workspace.newSession(in: a.id, engine: .fake)
        let controller = await workspace.controller(for: old)
        await controller.startOrWaitForOpen()
        let session = try #require(engine.opened.first)
        session.emit(.permissionModeChanged("default"))
        session.emit(.permissionModeChanged("acceptEdits"))
        _ = workspace.changeFolder(of: old, to: folderB)
        await waitUntil { controller.request.permissionMode == "acceptEdits" }
        #expect(controller.request.permissionMode == "acceptEdits")
        #expect(await makeWorkspace().controller(for: old).request.permissionMode == nil)
        workspace.terminateAllNow()
    }

    @Test func aDeletedSessionGetsNoLateSettings() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        let session = try #require(engine.opened.first)
        session.emit(.permissionModeChanged("default"))
        session.emit(.permissionModeChanged("acceptEdits"))
        try await workspace.delete(ref)
        #expect(controller.request.permissionMode == "acceptEdits")
        #expect(await makeWorkspace().controller(for: ref).request.permissionMode == nil)
    }

    private func changeFolderKeepsABusySession(_ work: EngineEvent) async throws {
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let old = workspace.newSession(in: a.id, engine: .fake)
        let controller = await workspace.controller(for: old)
        await controller.startOrWaitForOpen()
        try #require(engine.opened.first).emit(work)
        await waitUntil { controller.isBusy }
        #expect(controller.model.items.allSatisfy { if case .user = $0 { false } else { true } })
        let new = try #require(workspace.changeFolder(of: old, to: folderB).ref)
        #expect(workspace.selection == new)
        #expect(workspace.sessions[a.id]?.map(\.ref) == [old])
        #expect(engine.opened.first?.closeCalls == 0)
        workspace.terminateAllNow()
    }

    @Test func changeFolderKeepsASessionWaitingForApproval() async throws {
        try await changeFolderKeepsABusySession(.approvalRequested(ApprovalRequest(
            id: "a1", toolCallID: nil,
            kind: .tool(name: "Tool", summary: "rm", detail: nil, sessionRule: nil, switchMode: nil))))
    }

    @Test func changeFolderKeepsASessionWithARunningTask() async throws {
        try await changeFolderKeepsABusySession(.taskStarted(TaskSnapshot(
            id: "b1", kind: .command, description: "build", toolCallID: nil, startedAt: nil)))
    }

    @Test func changeFolderKeepsASessionFromHistory() async throws {
        let id = newID()
        engine.list(id, title: "Earlier", in: folderA)
        let workspace = makeWorkspace()
        let a = workspace.addProject(folderA)
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: a.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await controller.setModel("sonnet")
        workspace.rename(ref, to: "Kept")
        #expect(!workspace.hasSavedHistory(ref))

        let new = try #require(workspace.changeFolder(of: ref, to: folderB).ref)
        #expect(workspace.selection == new)
        await workspace.refresh()
        #expect(workspace.sessions[a.id]?.map(\.title) == ["Kept"])
        #expect(await workspace.controller(for: ref).request.model == "sonnet")
        #expect(engine.requests.count == 1)
        workspace.terminateAllNow()
    }
    @Test func reportedFastModeIsNotStored() async throws {
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await controller.startOrWaitForOpen()
        await controller.setFastMode(true)
        let session = try #require(engine.opened.first)
        session.emit(.effortChanged("high"))
        session.emit(.fastModeChanged(isOn: false, unavailableReason: nil))
        session.emit(.effortChanged("low"))
        await waitUntil { controller.model.effort == "low" }
        #expect(controller.request.fastMode == true)
        let again = await makeWorkspace().controller(for: ref)
        #expect(again.request.fastMode == true)
        #expect(again.request.effort == "low")
        workspace.terminateAllNow()
    }

    // MARK: - History watching

    private func historyDirectory(_ name: String) -> URL {
        historyRoot.appending(path: name, directoryHint: .isDirectory)
    }

    private func changedFile(_ directory: URL, _ name: String = "session.jsonl") -> String {
        HistoryWatcher.canonicalPath(directory.appending(path: name))
    }

    /// Resolves history directories without an event stream; tests report changes themselves.
    private func startWatching(_ workspace: Workspace) async {
        workspace.startWatchingHistory(streamingEvents: false)
        await workspace.historyDirectoriesResolved()
    }

    private func runScheduledRefreshes(_ workspace: Workspace, expecting count: Int) async {
        await waitUntil { sleeper.waiting == count }
        #expect(sleeper.waiting == count)
        let pending = workspace.pendingHistoryRefreshes
        sleeper.resumeAll()
        for refresh in pending { await refresh.value }
        await workspace.historyDirectoriesResolved()
    }

    @Test func burstOfChangesRefreshesOnce() async {
        engine.setHistoryDirectories([historyDirectory("a")], for: folderA)
        engine.setHistoryDirectories([historyDirectory("b")], for: folderB)
        let workspace = makeWorkspace()
        _ = workspace.addProject(folderA)
        _ = workspace.addProject(folderB)
        await startWatching(workspace)
        let (listedA, listedB) = (engine.listings(of: folderA), engine.listings(of: folderB))

        for index in 0..<50 {
            let directory = historyDirectory(index.isMultiple(of: 2) ? "a" : "b")
            await workspace.historyChanged(paths: [changedFile(directory, "\(index).jsonl")])
        }
        #expect(engine.listings(of: folderA) == listedA)
        await runScheduledRefreshes(workspace, expecting: 1)
        #expect(sleeper.durations == [.seconds(2)])
        #expect(engine.listings(of: folderA) == listedA + 1)
        #expect(engine.listings(of: folderB) == listedB + 1)
        #expect(workspace.pendingHistoryRefreshes.isEmpty)
    }

    @Test func steadyChangesRefreshEachInterval() async {
        engine.setHistoryDirectories([historyDirectory("a")], for: folderA)
        let workspace = makeWorkspace()
        _ = workspace.addProject(folderA)
        await startWatching(workspace)
        let listed = engine.listings(of: folderA)

        for round in 1...3 {
            for _ in 0..<10 { await workspace.historyChanged(paths: [changedFile(historyDirectory("a"))]) }
            await runScheduledRefreshes(workspace, expecting: 1)
            #expect(engine.listings(of: folderA) == listed + round)
        }
    }

    @Test func onlyChangedProjectRefreshes() async {
        let folderC = URL(fileURLWithPath: "/tmp/shuttle-workspace/c", isDirectory: true)
        engine.setHistoryDirectories([historyDirectory("a")], for: folderA)
        engine.setHistoryDirectories([historyDirectory("b")], for: folderB)
        engine.setHistoryDirectories([historyRoot], for: folderC)
        let workspace = makeWorkspace()
        for folder in [folderA, folderB, folderC] { _ = workspace.addProject(folder) }
        await startWatching(workspace)
        let listed = [folderA, folderB, folderC].map(engine.listings(of:))

        await workspace.historyChanged(paths: [changedFile(historyDirectory("a"))])
        await runScheduledRefreshes(workspace, expecting: 1)
        #expect([folderA, folderB, folderC].map(engine.listings(of:)) == [listed[0] + 1, listed[1], listed[2]])

        await workspace.historyChanged(paths: [changedFile(historyDirectory("new"))])
        await runScheduledRefreshes(workspace, expecting: 1)
        #expect([folderA, folderB, folderC].map(engine.listings(of:)) == [listed[0] + 1, listed[1], listed[2] + 1])

        await workspace.historyChanged(paths: [HistoryWatcher.canonicalPath(storage.appending(path: "x.jsonl")),
                                               HistoryWatcher.canonicalPath(historyRoot) + "-other/x.jsonl"])
        #expect(workspace.pendingHistoryRefreshes.isEmpty)
    }

    @Test func refreshKeepsSelection() async {
        let id = newID()
        engine.list(id, title: "Fix bug", in: folderA)
        engine.setHistoryDirectories([historyDirectory("a")], for: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        await startWatching(workspace)
        let ref = SessionRef(engine: .fake, sessionID: id, projectID: project.id)
        let live = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = ref
        workspace.rename(ref, to: "Mine")

        engine.list(newID(), title: "From the terminal", updatedAt: Date(timeIntervalSince1970: 2000), in: folderA)
        await workspace.historyChanged(paths: [changedFile(historyDirectory("a"))])
        await runScheduledRefreshes(workspace, expecting: 1)
        #expect(workspace.selection == ref)
        #expect(titles(workspace, project) == ["New session", "From the terminal", "Mine"])
        #expect(workspace.sessions[project.id]?.map(\.ref).contains(live) == true)
        workspace.terminateAllNow()
    }

    @Test func newSessionFileAppearsWithoutRelaunch() async {
        engine.setHistoryDirectories([historyRoot], for: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        await startWatching(workspace)
        #expect(workspace.watchedHistoryDirectories == [HistoryWatcher.canonicalPath(historyRoot)])
        #expect(titles(workspace, project).isEmpty)

        let id = newID()
        engine.list(id, title: "Started elsewhere", in: folderA)
        engine.setHistoryDirectories([historyDirectory("a")], for: folderA)
        await workspace.historyChanged(paths: [changedFile(historyDirectory("a"), "\(id).jsonl")])
        await runScheduledRefreshes(workspace, expecting: 1)
        #expect(titles(workspace, project) == ["Started elsewhere"])
        #expect(workspace.watchedHistoryDirectories == [HistoryWatcher.canonicalPath(historyDirectory("a"))])
    }

    @Test func watcherRefreshCannotBringBackADeletedSession() async throws {
        let id = newID()
        engine.list(id, title: "Doomed", in: folderA)
        engine.setHistoryDirectories([historyDirectory("a")], for: folderA)
        let workspace = makeWorkspace()
        let project = workspace.addProject(folderA)
        await workspace.refresh()
        await startWatching(workspace)

        await workspace.historyChanged(paths: [changedFile(historyDirectory("a"))])
        await waitUntil { sleeper.waiting == 1 }
        let pending = workspace.pendingHistoryRefreshes
        engine.holdNextListing()
        sleeper.resumeAll()
        await waitUntil { engine.isHoldingListing }
        try await workspace.delete(SessionRef(engine: .fake, sessionID: id, projectID: project.id))
        #expect(titles(workspace, project).isEmpty)
        engine.releaseListing()
        for refresh in pending { await refresh.value }
        #expect(titles(workspace, project).isEmpty)
    }

    @Test func watchedDirectoriesFollowProjects() async throws {
        engine.setHistoryDirectories([historyDirectory("a")], for: folderA)
        engine.setHistoryDirectories([historyDirectory("b"), historyDirectory("b.1")], for: folderB)
        let workspace = makeWorkspace()
        await startWatching(workspace)
        #expect(workspace.watchedHistoryDirectories.isEmpty)

        let a = workspace.addProject(folderA)
        await workspace.historyDirectoriesResolved()
        #expect(workspace.watchedHistoryDirectories == [changedFile(historyRoot, "a")])
        _ = workspace.addProject(folderB)
        await workspace.historyDirectoriesResolved()
        #expect(workspace.watchedHistoryDirectories == ["a", "b", "b.1"].map { changedFile(historyRoot, $0) })

        await workspace.historyChanged(paths: [changedFile(historyDirectory("a"))])
        await waitUntil { sleeper.waiting == 1 }
        let pending = workspace.pendingHistoryRefreshes
        let listed = engine.listings(of: folderA)
        try await workspace.removeProject(a.id)
        #expect(workspace.watchedHistoryDirectories == ["b", "b.1"].map { changedFile(historyRoot, $0) })
        #expect(workspace.pendingHistoryRefreshes.isEmpty)
        sleeper.resumeAll()
        for refresh in pending { await refresh.value }
        #expect(engine.listings(of: folderA) == listed)
    }

    @Test func stoppingCancelsPendingRefreshes() async {
        engine.setHistoryDirectories([historyDirectory("a")], for: folderA)
        let workspace = makeWorkspace()
        _ = workspace.addProject(folderA)
        await startWatching(workspace)
        let listed = engine.listings(of: folderA)

        await workspace.historyChanged(paths: [changedFile(historyDirectory("a"))])
        await waitUntil { sleeper.waiting == 1 }
        let pending = workspace.pendingHistoryRefreshes
        workspace.stopWatchingHistory()
        #expect(workspace.pendingHistoryRefreshes.isEmpty)
        #expect(workspace.watchedHistoryDirectories.isEmpty)
        sleeper.resumeAll()
        for refresh in pending { await refresh.value }
        #expect(engine.listings(of: folderA) == listed)
        await workspace.historyChanged(paths: [changedFile(historyDirectory("a"))])
        #expect(workspace.pendingHistoryRefreshes.isEmpty)
    }
}
