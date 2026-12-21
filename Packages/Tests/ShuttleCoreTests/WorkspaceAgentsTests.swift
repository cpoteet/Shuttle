import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

final class AgentsFakeSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let inputs = Mutex<[String]>([])
    private let closes = Mutex(0)

    init() {
        (events, continuation) = AsyncStream.makeStream()
    }

    var sent: [String] { inputs.withLock { $0 } }
    var closeCalls: Int { closes.withLock { $0 } }

    func emit(_ event: EngineEvent) { continuation.yield(event) }

    func send(_ input: UserInput) async throws { inputs.withLock { $0.append(input.text) } }
    func perform(_ control: SessionControl) async throws {}
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {}
    func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo {
        FileUndo(canUndo: false, files: [], error: nil)
    }
    func close() async {
        closes.withLock { $0 += 1 }
        continuation.yield(.ended(exitCode: 0))
        continuation.finish()
    }
    func terminateNow() {}
}

struct CatalogRefused: Error {}

/// Each open reports the next id of `assignedIDs` (else the request's), as an agent that assigns ids does.
final class AgentsFakeEngine: AgentEngine {
    private struct State {
        var assignedIDs: [String] = []
        var listed: [String: [SessionSummary]] = [:]
        var history: [String: [HistoryEntry]] = [:]
        var historyRequests: [String] = []
        var requests: [SessionRequest] = []
        var opened: [AgentsFakeSession] = []
        var deletions: [String] = []
        var catalog: Result<EngineCatalog, CatalogRefused> = .success(.empty)
        var catalogFolders: [URL] = []
    }

    let descriptor: EngineDescriptor
    private let state = Mutex(State())

    init(id: EngineID, displayName: String = "Fake", assignsSessionIDs: Bool = true, assignedIDs: [String] = []) {
        descriptor = EngineDescriptor(
            id: id, displayName: displayName, cliName: id.rawValue,
            capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                             changesModelInPlace: false, changesEffortInPlace: false,
                                             canUndoFiles: false, permissionModes: [], supportsFastMode: true,
                                             attachmentKinds: [], addsFoldersInPlace: false,
                                             assignsSessionIDs: assignsSessionIDs),
            bundledCatalog: .empty)
        state.withLock { $0.assignedIDs = assignedIDs }
    }

    var requests: [SessionRequest] { state.withLock { $0.requests } }
    var opened: [AgentsFakeSession] { state.withLock { $0.opened } }
    var deletions: [String] { state.withLock { $0.deletions } }
    var historyRequests: [String] { state.withLock { $0.historyRequests } }
    var catalogFolders: [URL] { state.withLock { $0.catalogFolders } }

    func list(_ id: String, title: String = "Listed", in folder: URL) {
        let summary = SessionSummary(id: id, engine: descriptor.id, folder: folder, title: title,
                                     updatedAt: Date(timeIntervalSince1970: 1000))
        state.withLock { $0.listed[FolderPath.key(folder), default: []].append(summary) }
    }

    func setHistory(_ entries: [HistoryEntry], of id: String) { state.withLock { $0.history[id] = entries } }

    func setCatalog(_ result: Result<EngineCatalog, CatalogRefused>) { state.withLock { $0.catalog = result } }

    func availability() async -> EngineAvailability { .missing(cliName: descriptor.cliName) }

    func open(_ request: SessionRequest) async throws -> any LiveSession {
        let session = AgentsFakeSession()
        let id = state.withLock { state in
            state.requests.append(request)
            state.opened.append(session)
            return state.assignedIDs.isEmpty ? nil : state.assignedIDs.removeFirst()
        }
        if let id = id ?? request.resumeSessionID ?? request.newSessionID {
            session.emit(.sessionStarted(id: id, model: nil))
        }
        return session
    }

    func sessions(in folder: URL) async -> [SessionSummary] {
        state.withLock { $0.listed[FolderPath.key(folder)] ?? [] }
    }

    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] {
        state.withLock { state in
            state.historyRequests.append(sessionID)
            return state.history[sessionID] ?? []
        }
    }

    func deleteSession(_ sessionID: String, in folder: URL) async throws {
        state.withLock { state in
            state.deletions.append(sessionID)
            for key in state.listed.keys { state.listed[key]?.removeAll { $0.id == sessionID } }
        }
    }

    func historyDirectories(for folder: URL) -> [URL] { [] }

    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { throw CatalogRefused() }

    func catalog(in folder: URL) async throws -> EngineCatalog {
        let result = state.withLock { state in
            state.catalogFolders.append(folder)
            return state.catalog
        }
        return try result.get()
    }
}

@MainActor
final class WorkspaceAgentsTests {
    private let storage = FileManager.default.temporaryDirectory
        .appending(path: "ShuttleWorkspaceAgentsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let folderA = URL(fileURLWithPath: "/tmp/shuttle-agents/a", isDirectory: true)
    private let folderB = URL(fileURLWithPath: "/tmp/shuttle-agents/b", isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: storage)
    }

    private func makeWorkspace(_ engines: [any AgentEngine]) -> Workspace {
        Workspace(engines: engines, storage: storage)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private static let modes = [PermissionModeOption(id: "ro", name: "Read only", summary: "Reads files"),
                                PermissionModeOption(id: "ws", name: "Workspace", summary: "Edits files")]

    private static func catalog(model: String, commands: [String] = [],
                                modes: [PermissionModeOption] = []) -> EngineCatalog {
        EngineCatalog(current: [ModelOption(id: model, displayName: model, summary: nil, resolvedID: nil,
                                            effortLevels: [], supportsFast: false, isRecommended: true)],
                      more: [],
                      commands: commands.map {
                          SlashCommand(name: $0, summary: "", argumentHint: nil, aliases: [], isAvailable: true)
                      },
                      permissionModes: modes)
    }

    private static func editTurn(_ messageID: UUID) -> [HistoryEntry] {
        let call = ToolCall(id: "edit", name: "Edit", kind: .edit, summary: "a.txt", filePath: "a.txt")
        let change = FileChange(path: "a.txt", isNewFile: false, hunks: [])
        let events: [EngineEvent] = [.turnStarted(.user), .userMessage(id: messageID, delivery: .started),
                                     .toolCall(call),
                                     .toolResult(ToolResult(toolCallID: call.id, isError: false, fileChange: change))]
        return [.userMessage(UserMessage(id: messageID, text: "edit"))] + events.map(HistoryEntry.event)
    }

    // MARK: - Agent-assigned ids

    @Test func assignedIDKeepsOneRow() async throws {
        let engine = AgentsFakeEngine(id: .fake, assignedIDs: ["agent-1"])
        let workspace = makeWorkspace([engine])
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await waitUntil { workspace.agentSessionID(of: ref) == "agent-1" }
        #expect(workspace.agentSessionID(of: ref) == "agent-1")
        workspace.rename(ref, to: "Draft")
        await controller.send("hi")
        await waitUntil { engine.opened.first?.sent == ["hi"] }

        engine.list("agent-1", title: "hi", in: folderA)
        await workspace.refresh()
        #expect(workspace.sessions[project.id]?.map(\.ref) == [ref])
        #expect(workspace.sessions[project.id]?.map(\.title) == ["Draft"])
        #expect(workspace.hasSavedHistory(ref))
        #expect(workspace.selection == ref)
        workspace.terminateAllNow()
    }

    @Test func reopenBeforeFirstMessageReplacesAlias() async throws {
        let engine = AgentsFakeEngine(id: .fake, assignedIDs: ["agent-1", "agent-2"])
        let workspace = makeWorkspace([engine])
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await waitUntil { workspace.agentSessionID(of: ref) == "agent-1" }
        #expect(await controller.suspend())
        await controller.start()
        await waitUntil { workspace.agentSessionID(of: ref) == "agent-2" }
        #expect(workspace.agentSessionID(of: ref) == "agent-2")
        #expect(engine.requests.map(\.resumeSessionID) == [nil, nil])

        await controller.send("hi")
        engine.list("agent-2", in: folderA)
        await workspace.refresh()
        #expect(workspace.sessions[project.id]?.map(\.ref) == [ref])
        #expect(makeWorkspace([engine]).agentSessionID(of: ref) == "agent-2")
        workspace.terminateAllNow()
    }

    @Test func aliasSurvivesRelaunch() async throws {
        let engine = AgentsFakeEngine(id: .fake, assignedIDs: ["agent-1"])
        let workspace = makeWorkspace([engine])
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await waitUntil { workspace.agentSessionID(of: ref) == "agent-1" }
        await controller.setModel("chosen-model")
        await controller.send("edit")
        let session = try #require(engine.opened.first)
        session.emit(.taskStarted(TaskSnapshot(id: "t1", kind: .command, description: "npm test", toolCallID: nil,
                                               startedAt: nil)))
        await waitUntil { controller.model.tasks.count == 1 }
        let messageID = UUID()
        controller.onUndone?([messageID])
        await workspace.activityWritten()
        engine.list("agent-1", in: folderA)
        engine.setHistory(Self.editTurn(messageID), of: "agent-1")
        workspace.terminateAllNow()

        let reloaded = makeWorkspace([engine])
        #expect(reloaded.selection == ref)
        await reloaded.refresh()
        #expect(reloaded.selection == ref)
        #expect(reloaded.sessions[project.id]?.map(\.ref) == [ref])
        let again = await reloaded.controller(for: ref)
        #expect(engine.historyRequests == ["agent-1"])
        #expect(again.request.resumeSessionID == "agent-1")
        #expect(again.request.model == "chosen-model")
        #expect(again.model.tasks.map(\.id) == ["t1"])
        #expect(again.model.turns.map(\.isUndone) == [true])
        reloaded.terminateAllNow()
    }

    @Test func deleteUsesAgentIDAndForgetsAlias() async throws {
        let engine = AgentsFakeEngine(id: .fake, assignedIDs: ["agent-1"])
        let workspace = makeWorkspace([engine])
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        await waitUntil { workspace.agentSessionID(of: ref) == "agent-1" }
        await controller.send("hi")
        let session = try #require(engine.opened.first)
        session.emit(.turnStarted(.user))
        session.emit(.turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0,
                                             cacheReadTokens: 0, durationMs: nil, outcome: .completed)))
        await waitUntil { workspace.canDelete(ref) }
        engine.list("agent-1", in: folderA)
        await workspace.refresh()

        try await workspace.delete(ref)
        #expect(engine.deletions == ["agent-1"])
        #expect(workspace.agentSessionID(of: ref) == ref.sessionID)
        #expect(workspace.sessions[project.id] == [])
        #expect(makeWorkspace([engine]).agentSessionID(of: ref) == ref.sessionID)
    }

    @Test func idsTheAgentKeepsGetNoAlias() async throws {
        let engine = AgentsFakeEngine(id: .fake, assignsSessionIDs: false)
        let workspace = makeWorkspace([engine])
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        await waitUntil { controller.model.sessionID == ref.sessionID }
        #expect(workspace.agentSessionID(of: ref) == ref.sessionID)
        workspace.terminateAllNow()
    }

    // MARK: - One agent per session

    @Test func changeEngineSwitchesEmptySessionOnly() async throws {
        let first = AgentsFakeEngine(id: .fake, displayName: "A", assignedIDs: ["agent-1"])
        let second = AgentsFakeEngine(id: .otherFake, displayName: "B")
        let workspace = makeWorkspace([first, second])
        let project = workspace.addProject(folderA)
        let old = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = old
        let controller = await workspace.controller(for: old)
        await controller.startOrWaitForOpen()
        await waitUntil { workspace.agentSessionID(of: old) == "agent-1" }
        #expect(workspace.agentSessionID(of: old) == "agent-1")
        await controller.setModel("a-model")
        await controller.setEffort("high")
        await controller.setPermissionMode("plan")
        await controller.setFastMode(true)
        await controller.addExtraFolder(folderB)

        let new = workspace.changeEngine(of: old, to: .otherFake, model: "b-model")
        #expect(new != old)
        #expect(new.engine == .otherFake)
        #expect(new.projectID == project.id)
        #expect(workspace.selection == new)
        #expect(workspace.sessions[project.id]?.map(\.ref) == [new])
        #expect(workspace.newSessionEngine == .otherFake)
        await waitUntil { second.requests.count == 1 }
        let request = try #require(second.requests.first)
        #expect(request.newSessionID == new.sessionID)
        #expect(request.model == "b-model")
        #expect(request.effort == nil)
        #expect(request.permissionMode == nil)
        #expect(request.fastMode == nil)
        #expect(request.extraFolders == [folderB])
        await waitUntil { first.opened.first?.closeCalls == 1 }
        #expect(first.opened.first?.closeCalls == 1)
        #expect(workspace.agentSessionID(of: old) == old.sessionID)
        #expect(makeWorkspace([first, second]).agentSessionID(of: old) == old.sessionID)

        await workspace.controller(for: new).send("hi")
        #expect(workspace.changeEngine(of: new, to: .fake, model: "a-model") == new)
        #expect(workspace.selection == new)
        workspace.terminateAllNow()
    }

    @Test func newSessionEngineFollowsLastSend() async throws {
        let first = AgentsFakeEngine(id: .fake, displayName: "A")
        let second = AgentsFakeEngine(id: .otherFake, displayName: "B")
        let workspace = makeWorkspace([first, second])
        #expect(workspace.engineDescriptors.map(\.id) == [.fake, .otherFake])
        #expect(workspace.newSessionEngine == .fake)
        let project = workspace.addProject(folderA)
        let b = workspace.newSession(in: project.id, engine: .otherFake)
        #expect(workspace.newSessionEngine == .fake)
        let bController = await workspace.controller(for: b)
        await bController.send("hi")
        #expect(workspace.newSessionEngine == .otherFake)
        #expect(makeWorkspace([first, second]).newSessionEngine == .otherFake)

        let a = workspace.newSession(in: project.id, engine: .fake)
        await workspace.controller(for: a).send("hi")
        #expect(workspace.newSessionEngine == .fake)
        await bController.send("again")
        #expect(workspace.newSessionEngine == .otherFake)
        #expect(makeWorkspace([first]).newSessionEngine == .fake)
        workspace.terminateAllNow()
    }

    @Test func newSessionSendsNoDefaults() async throws {
        let engine = AgentsFakeEngine(id: .fake)
        let workspace = makeWorkspace([engine])
        let project = workspace.addProject(folderA)
        let ref = workspace.newSession(in: project.id, engine: .fake)
        await waitUntil { !engine.requests.isEmpty }
        let request = try #require(engine.requests.first)
        #expect(request.newSessionID == ref.sessionID)
        #expect(request.model == nil)
        #expect(request.effort == nil)
        #expect(request.permissionMode == nil)
        #expect(request.fastMode == nil)
        workspace.terminateAllNow()
    }

    // MARK: - Catalogs

    @Test func refreshCatalogsAsksEveryEngine() async throws {
        let first = AgentsFakeEngine(id: .fake)
        let second = AgentsFakeEngine(id: .otherFake)
        first.setCatalog(.success(Self.catalog(model: "a-model", commands: ["review"])))
        second.setCatalog(.success(Self.catalog(model: "b-model")))
        let workspace = makeWorkspace([first, second])
        _ = workspace.addProject(folderA)
        let b = workspace.addProject(folderB)
        workspace.selection = SessionRef(engine: .fake, sessionID: "s", projectID: b.id)

        await workspace.refreshCatalogs()
        #expect(first.catalogFolders.map(FolderPath.key) == [FolderPath.key(folderB)])
        #expect(second.catalogFolders.map(FolderPath.key) == [FolderPath.key(folderB)])
        #expect(workspace.catalogs[.fake]?.current.map(\.id) == ["a-model"])
        #expect(workspace.catalog(for: .fake, folder: folderB).commands.map(\.name) == ["review"])
        #expect(workspace.catalogs[.otherFake]?.current.map(\.id) == ["b-model"])

        second.setCatalog(.failure(CatalogRefused()))
        workspace.selection = nil
        await workspace.refreshCatalogs()
        #expect(second.catalogFolders.map(FolderPath.key) == [folderB, folderA].map(FolderPath.key))
        #expect(workspace.catalogs[.otherFake]?.current.map(\.id) == ["b-model"])
        #expect(makeWorkspace([first, second]).catalogs[.otherFake]?.current.map(\.id) == ["b-model"])
    }

    @Test func reportedPermissionModesPersist() async throws {
        let engine = AgentsFakeEngine(id: .fake)
        engine.setCatalog(.success(Self.catalog(model: "a-model", modes: Self.modes)))
        let workspace = makeWorkspace([engine])
        let project = workspace.addProject(folderA)
        await workspace.refreshCatalogs()
        #expect(workspace.catalogs[.fake]?.permissionModes == Self.modes)
        #expect(workspace.catalog(for: .fake, folder: folderA).permissionModes == Self.modes)

        let ref = workspace.newSession(in: project.id, engine: .fake)
        let controller = await workspace.controller(for: ref)
        #expect(controller.model.catalog?.permissionModes == Self.modes)
        await waitUntil { engine.opened.count == 1 }
        let commandsOnly = EngineCatalog(current: [], more: [], commands: [
            SlashCommand(name: "review", summary: "", argumentHint: nil, aliases: [], isAvailable: true),
        ])
        try #require(engine.opened.first).emit(.catalog(commandsOnly))
        await waitUntil { workspace.catalog(for: .fake, folder: folderA).commands.count == 1 }
        #expect(workspace.catalog(for: .fake, folder: folderA).permissionModes == Self.modes)
        workspace.terminateAllNow()

        let reloaded = makeWorkspace([engine])
        #expect(reloaded.catalogs[.fake]?.permissionModes == Self.modes)
        #expect(reloaded.catalog(for: .fake, folder: folderA).permissionModes == Self.modes)
    }
}
