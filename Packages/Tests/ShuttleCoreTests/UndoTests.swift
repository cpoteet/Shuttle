import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

private struct UndoCall: Equatable {
    let messageID: UUID
    let preview: Bool
}

private struct OpenRefused: LocalizedError {
    var errorDescription: String? { "The agent could not start." }
}

private struct RewindFailure: LocalizedError {
    var errorDescription: String? { "Claude did not accept the request: No file checkpoint found for this message." }
}

private final class CallLog: Sendable {
    private let entries = Mutex<[String]>([])

    func add(_ entry: String) { entries.withLock { $0.append(entry) } }
    var all: [String] { entries.withLock { $0 } }
}

private final class UndoSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let log: CallLog
    private let currentPreview: Mutex<FileUndo>
    private let rewindError: (any Error)?
    private let performing: @Sendable (SessionControl) async throws -> Void
    private let calls = Mutex<[UndoCall]>([])
    private let sentTexts = Mutex<[String]>([])
    private let holdsRewind = Mutex(false)
    private let heldRewind = Mutex<CheckedContinuation<Void, Never>?>(nil)

    init(emitting scripted: [EngineEvent] = [], log: CallLog = CallLog(),
         preview: FileUndo = FileUndo(canUndo: true, files: [], error: nil), rewindError: (any Error)? = nil,
         performing: @escaping @Sendable (SessionControl) async throws -> Void = { _ in }) {
        (events, continuation) = AsyncStream.makeStream()
        self.log = log
        currentPreview = Mutex(preview)
        self.rewindError = rewindError
        self.performing = performing
        scripted.forEach { continuation.yield($0) }
    }

    var undoCalls: [UndoCall] { calls.withLock { $0 } }
    var sent: [String] { sentTexts.withLock { $0 } }

    func answerPreviews(with preview: FileUndo) { currentPreview.withLock { $0 = preview } }

    /// The next rewind waits for `releaseRewind()`.
    func holdRewind() { holdsRewind.withLock { $0 = true } }
    var isHoldingRewind: Bool { heldRewind.withLock { $0 != nil } }
    func releaseRewind() {
        heldRewind.withLock { held in
            held?.resume()
            held = nil
        }
    }

    func emit(_ event: EngineEvent) { continuation.yield(event) }

    func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo {
        calls.withLock { $0.append(UndoCall(messageID: messageID, preview: preview)) }
        log.add(preview ? "preview" : "rewind")
        if preview { return currentPreview.withLock { $0 } }
        if holdsRewind.withLock({ $0 }) {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                heldRewind.withLock { $0 = waiter }
            }
        }
        if let rewindError { throw rewindError }
        return FileUndo(canUndo: true, files: [], error: nil)
    }

    func send(_ input: UserInput) async throws {
        sentTexts.withLock { $0.append(input.text) }
        log.add("send \(input.text)")
    }
    func perform(_ control: SessionControl) async throws { try await performing(control) }
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {}
    func close() async {
        continuation.yield(.ended(exitCode: 0))
        continuation.finish()
    }
    func terminateNow() {}
}

private final class UndoEngine: AgentEngine {
    let descriptor: EngineDescriptor
    let session: UndoSession
    private let log: CallLog
    private let entries: [HistoryEntry]
    private let requests = Mutex<[SessionRequest]>([])
    private let opensToFail: Mutex<Int>
    private let holdsOpen = Mutex(false)
    private let heldOpen = Mutex<CheckedContinuation<Void, Never>?>(nil)

    init(session: UndoSession, log: CallLog = CallLog(), entries: [HistoryEntry] = [], canUndoFiles: Bool = true,
         failingOpens: Int = 0) {
        descriptor = EngineDescriptor(
            id: .fake, displayName: "Fake", cliName: "fake",
            capabilities: EngineCapabilities(acceptsInputMidTurn: true, canInterrupt: true, canStopTasks: true,
                                             changesModelInPlace: true, changesEffortInPlace: true,
                                             canUndoFiles: canUndoFiles, permissionModes: [],
                                             supportsFastMode: false, attachmentKinds: [], addsFoldersInPlace: false),
            bundledCatalog: .empty)
        self.session = session
        self.log = log
        self.entries = entries
        opensToFail = Mutex(failingOpens)
    }

    var openRequests: [SessionRequest] { requests.withLock { $0 } }

    /// The next open waits for `releaseOpen()`.
    func holdOpen() { holdsOpen.withLock { $0 = true } }
    var isHoldingOpen: Bool { heldOpen.withLock { $0 != nil } }
    func releaseOpen() {
        heldOpen.withLock { held in
            held?.resume()
            held = nil
        }
    }

    func availability() async -> EngineAvailability { .missing(cliName: "fake") }
    func open(_ request: SessionRequest) async throws -> any LiveSession {
        requests.withLock { $0.append(request) }
        log.add("open \(request.resumeSessionID ?? "new")")
        let fails = opensToFail.withLock { left in
            defer { left = max(left - 1, 0) }
            return left > 0
        }
        if fails { throw OpenRefused() }
        if holdsOpen.withLock({ $0 }) {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                heldOpen.withLock { $0 = waiter }
            }
        }
        return session
    }
    func sessions(in folders: [URL]) async throws -> [SessionSummary] { [] }
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] { entries }
    func deleteSession(_ sessionID: String, in folder: URL) async throws {}
    func historyDirectories(for folder: URL) -> [URL] { [] }
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { throw CocoaError(.fileNoSuchFile) }
    func catalog(in folder: URL) async throws -> EngineCatalog { .empty }
}

private let finished = TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0, cacheReadTokens: 0,
                                 durationMs: 10, outcome: .completed)

private func edits(_ paths: [String], tag: String) -> [EngineEvent] {
    paths.enumerated().flatMap { index, path -> [EngineEvent] in
        let call = ToolCall(id: "\(tag)-\(index)", name: "Edit", kind: .edit, summary: path, filePath: path)
        let change = FileChange(path: path, isNewFile: false, hunks: [])
        return [.toolCall(call), .toolResult(ToolResult(toolCallID: call.id, isError: false, fileChange: change))]
    }
}

private func userTurn(_ messageID: UUID, editing paths: [String], finishing: Bool = true) -> [EngineEvent] {
    [.turnStarted(.user), .userMessage(id: messageID, delivery: .started)]
        + edits(paths, tag: messageID.uuidString) + (finishing ? [.turnFinished(finished)] : [])
}

private func agentTurn(editing paths: [String], tag: String) -> [EngineEvent] {
    [.turnStarted(.agent)] + edits(paths, tag: tag) + [.turnFinished(finished)]
}

@MainActor
private func withFolder(_ body: (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("shuttle-undo-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(folder)
}

private func write(_ text: String, to path: String) throws {
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
}

@MainActor
struct UndoTests {
    private let request = SessionRequest(folder: URL(fileURLWithPath: "/tmp"))

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Started, with every scripted turn applied and its file hashes recorded.
    private func liveController(_ session: UndoSession, turns: Int,
                                canUndoFiles: Bool = true) async -> SessionController {
        let controller = SessionController(engine: UndoEngine(session: session, canUndoFiles: canUndoFiles),
                                           request: request)
        await controller.start()
        await waitUntil { controller.model.turns.count == turns && !controller.model.isTurnRunning }
        for turn in controller.model.turns { _ = await controller.recordedHashes(turnID: turn.id) }
        return controller
    }

    // MARK: Changed since the reply

    @Test func changedSinceListsLaterAndEditedFiles() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            let b = folder.appendingPathComponent("b.txt").path
            try write("v1", to: a)
            let messageID = UUID()
            let session = UndoSession(emitting: userTurn(messageID, editing: [a]),
                                      preview: FileUndo(canUndo: true, files: [a, b], error: nil))
            let controller = await liveController(session, turns: 1)
            #expect(await controller.recordedHashes(turnID: "turn-1")?[a] != nil)
            try write("edited by hand", to: a)
            let plan = await controller.planUndo(turnID: "turn-1")
            let contents = await UndoCheck.hashes(of: [a, b])
            #expect(plan == UndoPlan(turnID: "turn-1", files: [a, b], changedSince: [a, b], isKnown: true,
                                     mustAsk: true, error: nil, turnCount: 1, contents: contents))
            #expect(session.undoCalls == [UndoCall(messageID: messageID, preview: true)])
            await controller.close()
        }
    }

    @Test func nothingChangedDoesNotAsk() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            try write("v1", to: a)
            let session = UndoSession(emitting: userTurn(UUID(), editing: [a]),
                                      preview: FileUndo(canUndo: true, files: [a], error: nil))
            let controller = await liveController(session, turns: 1)
            try write("v1", to: a)
            let plan = await controller.planUndo(turnID: "turn-1")
            let contents = await UndoCheck.hashes(of: [a])
            #expect(plan == UndoPlan(turnID: "turn-1", files: [a], changedSince: [], isKnown: true, mustAsk: false,
                                     error: nil, turnCount: 1, contents: contents))
            await controller.close()
        }
    }

    @Test func editDuringTheReplyIsNotBakedIn() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            try write("claude's edit", to: a)
            let messageID = UUID()
            let session = UndoSession(emitting: Array(userTurn(messageID, editing: [a]).dropLast()),
                                      preview: FileUndo(canUndo: true, files: [a], error: nil))
            let controller = SessionController(engine: UndoEngine(session: session), request: request)
            await controller.start()
            await waitUntil { controller.model.turns.first.map(controller.model.changedFiles(of:))?.isEmpty == false }
            #expect(await controller.recordedHashes(turnID: "turn-1")?[a] != nil)
            try write("chris's edit before the reply ended", to: a)
            session.emit(.turnFinished(finished))
            await waitUntil { !controller.model.isTurnRunning }
            let plan = await controller.planUndo(turnID: "turn-1")
            #expect(plan.changedSince == [a])
            #expect(plan.mustAsk)
            await controller.close()
        }
    }

    @Test func latestResultForAFileWins() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            try write("first edit", to: a)
            let session = UndoSession(emitting: [.turnStarted(.user), .userMessage(id: UUID(), delivery: .started)]
                                          + edits([a], tag: "one"),
                                      preview: FileUndo(canUndo: true, files: [a], error: nil))
            let controller = SessionController(engine: UndoEngine(session: session), request: request)
            await controller.start()
            await waitUntil { controller.model.turns.first.map(controller.model.changedFiles(of:))?.isEmpty == false }
            _ = await controller.recordedHashes(turnID: "turn-1")
            try write("second edit", to: a)
            (edits([a], tag: "two") + [.turnFinished(finished)]).forEach(session.emit)
            await waitUntil { !controller.model.isTurnRunning }
            let plan = await controller.planUndo(turnID: "turn-1")
            #expect(plan.changedSince == [])
            #expect(plan.mustAsk == false)
            await controller.close()
        }
    }

    @Test func deletedFileCountsAsChanged() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            try write("v1", to: a)
            let session = UndoSession(emitting: userTurn(UUID(), editing: [a]),
                                      preview: FileUndo(canUndo: true, files: [a], error: nil))
            let controller = await liveController(session, turns: 1)
            try FileManager.default.removeItem(atPath: a)
            let plan = await controller.planUndo(turnID: "turn-1")
            #expect(plan.changedSince == [a])
            #expect(plan.mustAsk)
            await controller.close()
        }
    }

    @Test func changedSinceRules() {
        let unknown = UndoCheck.changedSince(preview: ["/p/a"], own: ["/p/a"], recorded: nil, current: ["/p/a": Data()])
        #expect(unknown.known == false)
        #expect(unknown.paths == [])
        let noEntry = UndoCheck.changedSince(preview: ["/p/a"], own: ["/p/a"], recorded: [:],
                                             current: ["/p/a": Data([1])])
        #expect(noEntry.known)
        #expect(noEntry.paths == ["/p/a"])
        let ownNotInPreview = UndoCheck.changedSince(preview: ["/p/b"], own: ["/p/a"], recorded: ["/p/a": Data([1])],
                                                     current: ["/p/a": Data([2])])
        #expect(ownNotInPreview.paths == ["/p/b", "/p/a"])
    }

    @Test func unknownStateAlwaysAsks() async {
        let messageID = UUID()
        let session = UndoSession(preview: FileUndo(canUndo: true, files: ["/p/a"], error: nil))
        let engine = UndoEngine(session: session, entries: Self.history(messageID, editing: ["/p/a"]))
        let controller = SessionController(engine: engine, request: Self.resumed)
        await controller.loadHistory()
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(plan == UndoPlan(turnID: "turn-1", files: ["/p/a"], changedSince: [], isKnown: false, mustAsk: true,
                                 error: nil, turnCount: 1, contents: ["/p/a": nil]))
        await controller.close()
    }

    @Test func unknownStateWithLaterFilesIsStillUnknown() async {
        let messageID = UUID()
        let session = UndoSession(preview: FileUndo(canUndo: true, files: ["/p/a", "/p/b"], error: nil))
        let engine = UndoEngine(session: session, entries: Self.history(messageID, editing: ["/p/a"]))
        let controller = SessionController(engine: engine, request: Self.resumed)
        await controller.loadHistory()
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(plan == UndoPlan(turnID: "turn-1", files: ["/p/a", "/p/b"], changedSince: ["/p/b"], isKnown: false,
                                 mustAsk: true, error: nil, turnCount: 1, contents: ["/p/a": nil, "/p/b": nil]))
        await controller.close()
    }

    @Test func previewThatCannotUndoCarriesItsError() async {
        let session = UndoSession(emitting: userTurn(UUID(), editing: ["/p/a"]),
                                  preview: FileUndo(canUndo: false, files: [],
                                                    error: "No file checkpoint found for this message."))
        let controller = await liveController(session, turns: 1)
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(plan.error == "No file checkpoint found for this message.")
        #expect(await controller.undo(plan) == .failed)
        #expect(session.undoCalls.map(\.preview) == [true])
        await controller.close()
    }

    // MARK: Availability

    @Test func agentTurnWithoutAnEarlierMessageOffersNoUndo() async {
        let session = UndoSession(emitting: agentTurn(editing: ["/p/a"], tag: "agent"))
        let controller = await liveController(session, turns: 1)
        #expect(controller.undoAvailability(turnID: "turn-1") == .noUndoPoint)
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(plan.error != nil)
        #expect(session.undoCalls.isEmpty)
        await controller.close()
    }

    @Test func agentTurnUndoesFromTheMessageBeforeIt() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            try write("v1", to: a)
            let first = UUID()
            let session = UndoSession(emitting: userTurn(first, editing: []) + agentTurn(editing: [a], tag: "agent"),
                                      preview: FileUndo(canUndo: true, files: [a], error: nil))
            let controller = await liveController(session, turns: 2)
            var reported: [[UUID]] = []
            controller.onUndone = { reported.append($0) }
            #expect(controller.undoAvailability(turnID: "turn-1") == nil)
            #expect(controller.undoAvailability(turnID: "turn-2") == .availableFromEarlierReply)
            let plan = await controller.planUndo(turnID: "turn-2")
            let contents = await UndoCheck.hashes(of: [a])
            #expect(plan == UndoPlan(turnID: "turn-2", files: [a], changedSince: [], isKnown: true, mustAsk: true,
                                     error: nil, turnCount: 2, anchorTurnID: "turn-1", contents: contents))
            #expect(plan.undoesEarlierReply)
            #expect(await controller.undo(plan) == .restored)
            #expect(session.undoCalls == [UndoCall(messageID: first, preview: true),
                                          UndoCall(messageID: first, preview: true),
                                          UndoCall(messageID: first, preview: false)])
            #expect(controller.model.turns.map(\.isUndone) == [true, true])
            #expect(controller.undoAvailability(turnID: "turn-2") == .undone)
            #expect(reported == [[first]])
            await controller.close()
        }
    }

    @Test func agentTurnAnchorsPastEarlierAgentTurns() async {
        let first = UUID()
        let session = UndoSession(emitting: userTurn(first, editing: ["/p/a"]) + agentTurn(editing: ["/p/b"], tag: "x")
                                      + agentTurn(editing: ["/p/c"], tag: "y"),
                                  preview: FileUndo(canUndo: true, files: ["/p/a", "/p/b", "/p/c"], error: nil))
        let controller = await liveController(session, turns: 3)
        let plan = await controller.planUndo(turnID: "turn-3")
        #expect(plan.anchorTurnID == "turn-1")
        #expect(plan.changedSince == ["/p/a", "/p/b", "/p/c"])
        #expect(plan.mustAsk)
        #expect(await controller.undo(plan) == .restored)
        #expect(session.undoCalls.map(\.messageID) == [first, first, first])
        #expect(controller.model.turns.map(\.isUndone) == [true, true, true])
        await controller.close()
    }

    @Test func anchoredPlanGoneStaleAsksAgain() async {
        let session = UndoSession(emitting: userTurn(UUID(), editing: []) + agentTurn(editing: ["/p/a"], tag: "agent"),
                                  preview: FileUndo(canUndo: true, files: ["/p/a"], error: nil))
        let controller = await liveController(session, turns: 2)
        let plan = await controller.planUndo(turnID: "turn-2")
        userTurn(UUID(), editing: []).forEach(session.emit)
        await waitUntil { controller.model.turns.count == 3 && !controller.model.isTurnRunning }
        guard case .changed(let fresh) = await controller.undo(plan) else {
            Issue.record("expected a fresh plan")
            await controller.close()
            return
        }
        #expect(fresh.anchorTurnID == "turn-1")
        #expect(!session.undoCalls.contains { !$0.preview })
        await controller.close()
    }

    @Test func undoDisabledWhileTurnRuns() async {
        let session = UndoSession(emitting: userTurn(UUID(), editing: ["/p/a"]))
        let controller = await liveController(session, turns: 1)
        #expect(controller.undoAvailability(turnID: "turn-1") == .available)
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(plan.error == nil)
        session.emit(.turnStarted(.agent))
        await waitUntil { controller.model.isTurnRunning }
        #expect(controller.undoAvailability(turnID: "turn-1") == .running)
        #expect(await controller.undo(plan) == .failed)
        #expect(session.undoCalls.map(\.preview) == [true])
        #expect(controller.model.turns[0].isUndone == false)
        let whileRunning = await controller.planUndo(turnID: "turn-1")
        #expect(whileRunning.error != nil)
        #expect(session.undoCalls.count == 1)
        await controller.close()
    }

    @Test func turnWithoutChangesHasNoUndo() async {
        let session = UndoSession(emitting: userTurn(UUID(), editing: []))
        let controller = await liveController(session, turns: 1)
        #expect(controller.undoAvailability(turnID: "turn-1") == nil)
        #expect(controller.undoAvailability(turnID: "turn-9") == nil)
        await controller.close()
    }

    @Test func engineWithoutUndoIsUnsupported() async {
        let session = UndoSession(emitting: userTurn(UUID(), editing: ["/p/a"]))
        let controller = await liveController(session, turns: 1, canUndoFiles: false)
        #expect(controller.undoAvailability(turnID: "turn-1") == .unsupported)
        await controller.close()
    }

    // MARK: Undo

    @Test func undoMarksLaterTurnsUndone() async {
        let first = UUID()
        let session = UndoSession(emitting: userTurn(first, editing: ["/p/a"]) + userTurn(UUID(), editing: ["/p/b"])
                                      + agentTurn(editing: ["/p/c"], tag: "agent") + userTurn(UUID(), editing: []))
        let controller = await liveController(session, turns: 4)
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(await controller.undo(plan) == .restored)
        #expect(controller.model.turns.map(\.isUndone) == [true, true, true, false])
        #expect(session.undoCalls.map(\.messageID) == [first, first, first])
        #expect(session.undoCalls.map(\.preview) == [true, true, false])
        #expect(controller.undoAvailability(turnID: "turn-1") == .undone)
        #expect(controller.undoAvailability(turnID: "turn-2") == .undone)
        await controller.close()
    }

    @Test func undoReportsEveryUndoneMessage() async {
        let (first, second) = (UUID(), UUID())
        let session = UndoSession(emitting: userTurn(first, editing: ["/p/a"]) + userTurn(second, editing: ["/p/b"])
                                      + agentTurn(editing: ["/p/c"], tag: "agent") + userTurn(UUID(), editing: []))
        let controller = await liveController(session, turns: 4)
        var reported: [[UUID]] = []
        controller.onUndone = { reported.append($0) }
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(await controller.undo(plan) == .restored)
        #expect(reported == [[first, second]])
        await controller.close()
    }

    @Test func historyKeepsUndoneMessagesUndone() async {
        let (undone, kept) = (UUID(), UUID())
        let entries = Self.history(undone, editing: ["/p/a"]) + [.event(.turnFinished(finished))]
            + Self.history(kept, editing: ["/p/b"])
        let engine = UndoEngine(session: UndoSession(), entries: entries)
        let controller = SessionController(engine: engine, request: Self.resumed)
        await controller.loadHistory(undone: [undone])
        #expect(controller.model.turns.map(\.isUndone) == [true, false])
        #expect(controller.undoAvailability(turnID: "turn-1") == .undone)
        #expect(controller.undoAvailability(turnID: "turn-2") == .available)
    }

    @Test func anOpeningTellsTheEngineWhatWasUndone() async {
        let (undone, kept) = (UUID(), UUID())
        let entries = Self.history(undone, editing: ["/p/a"]) + [.event(.turnFinished(finished))]
            + Self.history(kept, editing: ["/p/b"])
        let engine = UndoEngine(session: UndoSession(), entries: entries)
        let controller = SessionController(engine: engine, request: Self.resumed)
        var changes: [SessionRequest] = []
        controller.onRequestChanged = { changes.append($0) }
        await controller.loadHistory(undone: [undone, UUID()])
        await controller.start()
        #expect(engine.openRequests.map(\.undoneMessageIDs) == [[undone]])
        #expect(controller.request == Self.resumed)
        #expect(controller.requestWithQueuedSettings == Self.resumed)
        #expect(changes.isEmpty)
        await controller.close()
    }

    @Test func failedUndoShowsError() async {
        let session = UndoSession(emitting: userTurn(UUID(), editing: ["/p/a"]) + userTurn(UUID(), editing: ["/p/b"]),
                                  rewindError: RewindFailure())
        let controller = await liveController(session, turns: 2)
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(await controller.undo(plan) == .failed)
        #expect(controller.model.lastError
            == "Claude did not accept the request: No file checkpoint found for this message.")
        #expect(controller.model.turns.map(\.isUndone) == [false, false])
        await controller.close()
    }

    @Test func undoStartsAnIdleHistorySession() async {
        let messageID = UUID()
        let log = CallLog()
        let session = UndoSession(log: log, preview: FileUndo(canUndo: true, files: ["/p/a"], error: nil))
        let engine = UndoEngine(session: session, log: log, entries: Self.history(messageID, editing: ["/p/a"]))
        let controller = SessionController(engine: engine, request: Self.resumed)
        await controller.loadHistory()
        #expect(engine.openRequests.isEmpty)
        #expect(controller.undoAvailability(turnID: "turn-1") == .available)
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(plan.error == nil)
        #expect(engine.openRequests == [Self.resumed])
        #expect(log.all == ["open s1", "preview"])
        #expect(session.undoCalls == [UndoCall(messageID: messageID, preview: true)])
        #expect(await controller.undo(plan) == .restored)
        #expect(log.all == ["open s1", "preview", "preview", "rewind"])
        await controller.close()
    }

    @Test func planAfterTheSessionEndedReportsIt() async {
        let session = UndoSession(emitting: userTurn(UUID(), editing: ["/p/a"]))
        let controller = await liveController(session, turns: 1)
        await controller.close()
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(plan.error != nil)
        #expect(session.undoCalls.isEmpty)
    }

    // MARK: Plan gone stale before the undo

    @Test func replyFinishedAfterThePlanAsksAgain() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            let c = folder.appendingPathComponent("c.txt").path
            try write("v1", to: a)
            let session = UndoSession(emitting: userTurn(UUID(), editing: [a]),
                                      preview: FileUndo(canUndo: true, files: [a], error: nil))
            let controller = await liveController(session, turns: 1)
            let plan = await controller.planUndo(turnID: "turn-1")
            #expect(plan.mustAsk == false)
            agentTurn(editing: [c], tag: "late").forEach(session.emit)
            await waitUntil { controller.model.turns.count == 2 && !controller.model.isTurnRunning }
            session.answerPreviews(with: FileUndo(canUndo: true, files: [a, c], error: nil))
            let result = await controller.undo(plan)
            let contents = await UndoCheck.hashes(of: [a, c])
            #expect(result == .changed(UndoPlan(turnID: "turn-1", files: [a, c], changedSince: [c], isKnown: true,
                                                mustAsk: true, error: nil, turnCount: 2, contents: contents)))
            #expect(!session.undoCalls.contains { !$0.preview })
            #expect(controller.model.turns.map(\.isUndone) == [false, false])
            await controller.close()
        }
    }

    @Test func replyWithoutFileChangesAfterThePlanAsksAgain() async {
        let session = UndoSession(emitting: userTurn(UUID(), editing: ["/p/a"]),
                                  preview: FileUndo(canUndo: true, files: ["/p/a"], error: nil))
        let controller = await liveController(session, turns: 1)
        let plan = await controller.planUndo(turnID: "turn-1")
        agentTurn(editing: [], tag: "late").forEach(session.emit)
        await waitUntil { controller.model.turns.count == 2 && !controller.model.isTurnRunning }
        guard case .changed(let fresh) = await controller.undo(plan) else {
            Issue.record("expected a fresh plan")
            await controller.close()
            return
        }
        #expect(fresh.turnCount == 2)
        #expect(!session.undoCalls.contains { !$0.preview })
        await controller.close()
    }

    @Test func fileEditedAfterThePlanAsksAgain() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            try write("v1", to: a)
            let session = UndoSession(emitting: userTurn(UUID(), editing: [a]),
                                      preview: FileUndo(canUndo: true, files: [a], error: nil))
            let controller = await liveController(session, turns: 1)
            let plan = await controller.planUndo(turnID: "turn-1")
            #expect(plan.mustAsk == false)
            try write("edited while the dialog was open", to: a)
            let result = await controller.undo(plan)
            let contents = await UndoCheck.hashes(of: [a])
            #expect(result == .changed(UndoPlan(turnID: "turn-1", files: [a], changedSince: [a], isKnown: true,
                                                mustAsk: true, error: nil, turnCount: 1, contents: contents)))
            #expect(!session.undoCalls.contains { !$0.preview })
            await controller.close()
        }
    }

    @Test func unchangedSituationRestores() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            try write("v1", to: a)
            let session = UndoSession(emitting: userTurn(UUID(), editing: [a]),
                                      preview: FileUndo(canUndo: true, files: [a], error: nil))
            let controller = await liveController(session, turns: 1)
            let plan = await controller.planUndo(turnID: "turn-1")
            #expect(await controller.undo(plan) == .restored)
            #expect(session.undoCalls.map(\.preview) == [true, true, false])
            #expect(controller.model.turns[0].isUndone)
            await controller.close()
        }
    }

    @Test func aRewindInFlightIsBusy() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            try write("v1", to: a)
            let session = UndoSession(emitting: userTurn(UUID(), editing: [a]),
                                      preview: FileUndo(canUndo: true, files: [a], error: nil))
            let controller = await liveController(session, turns: 1)
            let plan = await controller.planUndo(turnID: "turn-1")
            #expect(!controller.isBusy)
            session.holdRewind()
            let undoing = Task { await controller.undo(plan) }
            await waitUntil { session.isHoldingRewind }
            #expect(controller.isBusy)
            session.releaseRewind()
            #expect(await undoing.value == .restored)
            #expect(!controller.isBusy)
            await controller.close()
        }
    }

    // MARK: Rewind safety

    @Test func previewLeavesAnUnsentMessageUnsent() async {
        let messageID = UUID()
        let session = UndoSession(preview: FileUndo(canUndo: true, files: ["/p/a"], error: nil))
        let engine = UndoEngine(session: session, entries: Self.history(messageID, editing: ["/p/a"]), failingOpens: 1)
        let controller = SessionController(engine: engine, request: Self.resumed)
        await controller.loadHistory()
        await controller.send("rename the files")
        #expect(controller.model.lastError == "The agent could not start.")
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(session.sent.isEmpty)
        #expect(plan.error == "A message is still waiting to be sent. Send again to deliver it, then undo.")
        #expect(session.undoCalls.isEmpty)
        await controller.close()
    }

    @Test func previewWaitsOutAMessageBehindAFolderRemoval() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        let session = UndoSession(preview: FileUndo(canUndo: true, files: ["/p/a"], error: nil)) { _ in
            for await _ in gate {}
            throw RequiresReopen()
        }
        let engine = UndoEngine(session: session, entries: Self.history(UUID(), editing: ["/p/a"]))
        var request = Self.resumed
        request.extraFolders = [URL(fileURLWithPath: "/b")]
        let controller = SessionController(engine: engine, request: request)
        await controller.loadHistory()
        await controller.start()
        let removing = Task { await controller.removeExtraFolder(URL(fileURLWithPath: "/b")) }
        await waitUntil { !controller.canSuspend }
        let itemCount = controller.model.items.count
        let sending = Task { await controller.send("rename the files") }
        await waitUntil { controller.model.items.count > itemCount }
        let refusal = "Wait for your message to be sent, then undo."
        try #require(await controller.planUndo(turnID: "turn-1").error == refusal)

        engine.holdOpen()
        release.finish()
        await waitUntil { engine.isHoldingOpen }
        #expect(await controller.planUndo(turnID: "turn-1").error == refusal)
        #expect(session.undoCalls.isEmpty)
        engine.releaseOpen()
        await removing.value
        await sending.value
        await controller.close()
    }

    @Test func previewWaitsOutAMessageStillOpeningTheSession() async {
        let messageID = UUID()
        let session = UndoSession(preview: FileUndo(canUndo: true, files: ["/p/a"], error: nil))
        let engine = UndoEngine(session: session, entries: Self.history(messageID, editing: ["/p/a"]))
        let controller = SessionController(engine: engine, request: Self.resumed)
        await controller.loadHistory()
        engine.holdOpen()
        let sending = Task { await controller.send("rename the files") }
        await waitUntil { engine.isHoldingOpen }
        let plan = await controller.planUndo(turnID: "turn-1")
        #expect(plan.error == "Wait for your message to be sent, then undo.")
        engine.releaseOpen()
        await sending.value
        #expect(session.sent == ["rename the files"])
        #expect(session.undoCalls.isEmpty)
        await controller.close()
    }

    @Test func ownFileChangedAgainWhileConfirmingAsksAgain() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            try write("v1", to: a)
            let session = UndoSession(emitting: userTurn(UUID(), editing: [a]),
                                      preview: FileUndo(canUndo: true, files: [a], error: nil))
            let controller = await liveController(session, turns: 1)
            try write("v2", to: a)
            let plan = await controller.planUndo(turnID: "turn-1")
            #expect(plan.changedSince == [a])
            try write("v3", to: a)
            guard case .changed(let fresh) = await controller.undo(plan) else {
                Issue.record("expected a fresh plan")
                await controller.close()
                return
            }
            #expect(fresh.changedSince == [a])
            #expect(!session.undoCalls.contains { !$0.preview })
            #expect(await controller.undo(fresh) == .restored)
            await controller.close()
        }
    }

    @Test func laterReplysFileChangedWhileConfirmingAsksAgain() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            let b = folder.appendingPathComponent("b.txt").path
            try write("v1", to: a)
            try write("later reply", to: b)
            let session = UndoSession(emitting: userTurn(UUID(), editing: [a]) + userTurn(UUID(), editing: [b]),
                                      preview: FileUndo(canUndo: true, files: [a, b], error: nil))
            let controller = await liveController(session, turns: 2)
            let plan = await controller.planUndo(turnID: "turn-1")
            #expect(plan.changedSince == [b])
            try write("edited by hand while the dialog was open", to: b)
            guard case .changed = await controller.undo(plan) else {
                Issue.record("expected a fresh plan")
                await controller.close()
                return
            }
            #expect(!session.undoCalls.contains { !$0.preview })
            await controller.close()
        }
    }

    @Test func aMessageSentDuringTheRewindWaitsForIt() async {
        let log = CallLog()
        let session = UndoSession(emitting: userTurn(UUID(), editing: ["/p/a"]), log: log,
                                  preview: FileUndo(canUndo: true, files: ["/p/a"], error: nil))
        let controller = await liveController(session, turns: 1)
        let plan = await controller.planUndo(turnID: "turn-1")
        session.holdRewind()
        let undoing = Task { await controller.undo(plan) }
        await waitUntil { session.isHoldingRewind }
        let sending = Task { await controller.send("next") }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(session.sent.isEmpty)
        session.releaseRewind()
        #expect(await undoing.value == .restored)
        await sending.value
        #expect(log.all.suffix(2) == ["rewind", "send next"])
        await controller.close()
    }

    @Test func noSecondUndoWhileARewindIsInFlight() async {
        let session = UndoSession(emitting: userTurn(UUID(), editing: ["/p/a"]) + userTurn(UUID(), editing: ["/p/b"]),
                                  preview: FileUndo(canUndo: true, files: ["/p/a", "/p/b"], error: nil))
        let controller = await liveController(session, turns: 2)
        let plan = await controller.planUndo(turnID: "turn-2")
        session.holdRewind()
        let undoing = Task { await controller.undo(plan) }
        await waitUntil { session.isHoldingRewind }
        let second = await controller.planUndo(turnID: "turn-1")
        #expect(second.error != nil)
        #expect(session.undoCalls.map(\.preview) == [true, true, false])
        session.releaseRewind()
        #expect(await undoing.value == .restored)
        await controller.close()
    }

    @Test func aTurnArrivingDuringTheRewindIsNotMarked() async {
        let first = UUID()
        let session = UndoSession(emitting: userTurn(first, editing: ["/p/a"]),
                                  preview: FileUndo(canUndo: true, files: ["/p/a"], error: nil))
        let controller = await liveController(session, turns: 1)
        var reported: [[UUID]] = []
        controller.onUndone = { reported.append($0) }
        let plan = await controller.planUndo(turnID: "turn-1")
        session.holdRewind()
        let undoing = Task { await controller.undo(plan) }
        await waitUntil { session.isHoldingRewind }
        agentTurn(editing: ["/p/c"], tag: "late").forEach(session.emit)
        await waitUntil { controller.model.turns.count == 2 && !controller.model.isTurnRunning }
        session.releaseRewind()
        #expect(await undoing.value == .restored)
        #expect(controller.model.turns.map(\.isUndone) == [true, false])
        #expect(reported == [[first]])
        await controller.close()
    }

    @Test func anchoredPlanNamesOnlyFilesChangedAfterTheReply() async throws {
        try await withFolder { folder in
            let a = folder.appendingPathComponent("a.txt").path
            let b = folder.appendingPathComponent("b.txt").path
            try write("v1", to: a)
            try write("v1", to: b)
            let session = UndoSession(emitting: userTurn(UUID(), editing: [a]) + agentTurn(editing: [b], tag: "agent"),
                                      preview: FileUndo(canUndo: true, files: [a, b], error: nil))
            let controller = await liveController(session, turns: 2)
            let untouched = await controller.planUndo(turnID: "turn-2")
            #expect(untouched.anchorTurnID == "turn-1")
            #expect(untouched.changedSince == [])
            try write("edited by hand", to: b)
            let plan = await controller.planUndo(turnID: "turn-2")
            #expect(plan.changedSince == [b])
            #expect(plan.isKnown)
            #expect(plan.mustAsk)
            await controller.close()
        }
    }

    private static let resumed = SessionRequest(folder: URL(fileURLWithPath: "/tmp"), resumeSessionID: "s1")

    private static func history(_ messageID: UUID, editing paths: [String]) -> [HistoryEntry] {
        [.userMessage(UserMessage(id: messageID, text: "edit"))]
            + userTurn(messageID, editing: paths, finishing: false).map(HistoryEntry.event)
    }

    // MARK: Model

    @Test func markUndoneSkipsTurnsWithoutChanges() {
        let model = SessionModel()
        for event in userTurn(UUID(), editing: []) + userTurn(UUID(), editing: ["/p/a"])
            + userTurn(UUID(), editing: []) + userTurn(UUID(), editing: ["/p/b"]) {
            model.apply(event)
        }
        model.markUndone(from: "turn-2", before: 4)
        #expect(model.turns.map(\.isUndone) == [false, true, false, true])
    }
}
