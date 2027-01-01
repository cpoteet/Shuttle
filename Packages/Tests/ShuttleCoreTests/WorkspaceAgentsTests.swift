import Foundation
import Synchronization
import Testing
@testable import ShuttleCore

final class AgentsFakeSession: LiveSession {
    let events: AsyncStream<EngineEvent>
    private let continuation: AsyncStream<EngineEvent>.Continuation
    private let inputs = Mutex<[String]>([])
    private let closes = Mutex(0)
    private let performed = Mutex<[SessionControl]>([])
    private let titles: FakeTitles
    private let messages = Mutex<[UserInput]>([])
    private let familyAnswers = Mutex<[(id: String, answer: FamilyAnswer)]>([])
    private let failsSends = Mutex(false)
    let sendGate = Gate()

    init(titles: FakeTitles = FakeTitles()) {
        (events, continuation) = AsyncStream.makeStream()
        self.titles = titles
    }

    var sent: [String] { inputs.withLock { $0 } }
    var closeCalls: Int { closes.withLock { $0 } }
    var controls: [SessionControl] { performed.withLock { $0 } }

    func emit(_ event: EngineEvent) { continuation.yield(event) }

    var messagesSent: [UserInput] { messages.withLock { $0 } }
    var answers: [(id: String, answer: FamilyAnswer)] { familyAnswers.withLock { $0 } }
    func failSends(_ fails: Bool = true) { failsSends.withLock { $0 = fails } }

    func send(_ input: UserInput) async throws {
        await sendGate.pass()
        if failsSends.withLock({ $0 }) { throw CatalogRefused() }
        messages.withLock { $0.append(input) }
        inputs.withLock { $0.append(input.text) }
    }
    func answer(_ requestID: String, with answer: FamilyAnswer) async throws {
        familyAnswers.withLock { $0.append((requestID, answer)) }
    }
    func perform(_ control: SessionControl) async throws { performed.withLock { $0.append(control) } }
    func respond(to requestID: String, with decision: ApprovalDecision) async throws {}
    func makeTitle(for message: String) async throws -> String? { try await titles.title(for: message) }
    func close() async {
        closes.withLock { $0 += 1 }
        continuation.yield(.ended(exitCode: 0))
        continuation.finish()
    }
    private let servers = Mutex<[ToolServer]?>(nil)
    func setToolServers(_ list: [ToolServer]?) { servers.withLock { $0 = list } }
    func toolServers() async throws -> [ToolServer]? { servers.withLock { $0 } }
    let signIns = SignInScript()
    func signIn(to server: String, open: @escaping OpenSignInPage) async throws { try await signIns.run(server, open) }
    private let reconnects = Mutex<[String]>([])
    var reconnected: [String] { reconnects.withLock { $0 } }
    func reconnect(_ server: String) async { reconnects.withLock { $0.append(server) } }
    private let terminated = Mutex(0)
    var terminations: Int { terminated.withLock { $0 } }
    func terminateNow() { terminated.withLock { $0 += 1 } }
}

struct CatalogRefused: Error {}
struct ListingRefused: Error {}
struct AgentMissing: LocalizedError { var errorDescription: String? { "The agent is missing." } }

/// Callers of `pass()` wait while it holds, until they are released.
final class Gate: Sendable {
    private struct State {
        var holds = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    var waiting: Int { state.withLock { $0.waiting.count } }

    func hold() { state.withLock { $0.holds = true } }

    func pass() async {
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            let passes = state.withLock { state in
                if state.holds { state.waiting.append(waiter) }
                return !state.holds
            }
            if passes { waiter.resume() }
        }
    }

    /// Lets only the last one through; the others and later ones stay held.
    func releaseNewest() { state.withLock { $0.waiting.popLast() }?.resume() }

    func release() {
        let waiting = state.withLock { state in
            defer { state = State() }
            return state.waiting
        }
        for waiter in waiting { waiter.resume() }
    }
}

struct TitleRefused: Error {}

/// One engine's answers to `makeTitle(for:)`, in order; nil once they run out.
final class FakeTitles: Sendable {
    private struct State {
        var answers: [Result<String?, TitleRefused>] = []
        var asked: [String] = []
    }

    private let state = Mutex(State())
    /// Each call takes its answer, then waits here.
    let gate = Gate()

    var asked: [String] { state.withLock { $0.asked } }

    func answer(_ answers: Result<String?, TitleRefused>...) { state.withLock { $0.answers += answers } }

    func title(for message: String) async throws -> String? {
        let answer = state.withLock { state in
            state.asked.append(message)
            return state.answers.isEmpty ? .success(nil) : state.answers.removeFirst()
        }
        await gate.pass()
        return try answer.get()
    }
}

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
        var missingFolders: [URL] = []
        var advisory: String?
        var installation: EngineInstallation?
        var cliChanges = 0
        var untrusted: Set<URL> = []
        var trustAnswers: [URL: Bool] = [:]
        var resumeMode: String?
        var resumeFolders: [URL] = []
        var modeInEffect: String?
        var resumeModeBeneath: String?
        var inEffect: [String?: SessionDefaults] = [:]
        var inEffectModels: [String?] = []
        var holdsInEffect = false
        var heldInEffect: [CheckedContinuation<Void, Never>] = []
        var listingCalls: [[URL]] = []
        var failsListings = false
        var holdsListings = false
        var heldListings: [CheckedContinuation<Void, Never>] = []
        var failsListingsAfterDelete = false
        var answers: [URL: URL] = [:]
        var directories: [URL] = []
        var records = CompanionRecords()
        var recordReadings = 0
        var failsOpens = false
        var holdsSends = false
        var elsewhere: Set<String>?
        var serverList: Result<ToolServerList, CatalogRefused> = .success(ToolServerList(servers: []))
        var serverFolders: [URL] = []
        var failsTurningOn = false
        var agentState = AgentState.unknown
        var stateChecks = 0
        var hasCopyElsewhere = false
        var copyChecks = 0
        var signInCommand: CLICommand?
    }

    let descriptor: EngineDescriptor
    private let state = Mutex(State())
    /// Each call takes its answer, then waits here.
    let catalogGate = Gate()
    let installationGate = Gate()
    let cliChangeGate = Gate()
    let openGate = Gate()
    let recordsGate = Gate()
    let serversGate = Gate()
    /// Each `state()` takes its answer, then waits here.
    let stateGate = Gate()
    let historyGate = Gate()
    let titles = FakeTitles()

    init(id: EngineID, displayName: String = "Fake", assignsSessionIDs: Bool = true, assignedIDs: [String] = [],
         bundledCatalog: EngineCatalog = .empty, hasSubSessions: Bool = false,
         modesWithoutAsking: Set<String> = [], savesCopiesAtOpen: Bool = false) {
        descriptor = EngineDescriptor(
            id: id, displayName: displayName, cliName: id.rawValue,
            capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                             changesModelInPlace: false, changesEffortInPlace: false,
                                             permissionModes: [],
                                             modesWithoutAsking: modesWithoutAsking, supportsFastMode: true,
                                             attachmentKinds: [], addsFoldersInPlace: false,
                                             assignsSessionIDs: assignsSessionIDs,
                                             savesCopiesAtOpen: savesCopiesAtOpen,
                                             hasSubSessions: hasSubSessions),
            bundledCatalog: bundledCatalog)
        state.withLock { $0.assignedIDs = assignedIDs }
    }

    var requests: [SessionRequest] { state.withLock { $0.requests } }
    var opened: [AgentsFakeSession] { state.withLock { $0.opened } }
    var deletions: [String] { state.withLock { $0.deletions } }
    var historyRequests: [String] { state.withLock { $0.historyRequests } }
    var catalogFolders: [URL] { state.withLock { $0.catalogFolders } }
    /// The folders that did not exist when `open` or `catalog(in:)` was asked to start a process in them.
    var missingFolders: [URL] { state.withLock { $0.missingFolders } }

    func list(_ id: String, title: String = "Listed", hasTitle: Bool = false, at seconds: TimeInterval = 1000,
              in folder: URL) {
        let summary = SessionSummary(id: id, engine: descriptor.id, folder: folder, title: title,
                                     updatedAt: Date(timeIntervalSince1970: seconds), hasTitle: hasTitle)
        state.withLock { $0.listed[Self.realPath(folder), default: []].append(summary) }
    }

    /// The ids of the next opens; without any, a session keeps the id it is opened with.
    func assignIDs(_ ids: [String]) { state.withLock { $0.assignedIDs = ids } }

    func failOpens(_ fails: Bool = true) { state.withLock { $0.failsOpens = fails } }
    /// For the sessions opened from now on, until their `sendGate` is released.
    func holdSends() { state.withLock { $0.holdsSends = true } }

    /// The sessions another app runs; without it, the engine can't tell.
    func runElsewhere(_ ids: Set<String>?) { state.withLock { $0.elsewhere = ids } }

    func hasProcess(for sessionID: String) async -> Bool? { state.withLock { $0.elsewhere?.contains(sessionID) } }

    func unlistAll() { state.withLock { $0.listed = [:] } }

    private static func realPath(_ folder: URL) -> String { FolderPath.key(folder.resolvingSymlinksInPath()) }

    /// The folders of each `sessions(in:)` call.
    var listingCalls: [[URL]] { state.withLock { $0.listingCalls } }
    var heldListings: Int { state.withLock { $0.heldListings.count } }

    func failListings(_ fails: Bool) { state.withLock { $0.failsListings = fails } }

    func failListingsAfterDelete() { state.withLock { $0.failsListingsAfterDelete = true } }

    /// Summaries of `folder` name `answer` as their folder.
    func answer(for folder: URL, with answer: URL) { state.withLock { $0.answers[folder] = answer } }

    /// Each `sessions(in:)` waits for `releaseListings()`, then answers with what is listed by then.
    func holdListings() { state.withLock { $0.holdsListings = true } }

    /// Lets only the first held `sessions(in:)` answer; the others stay held.
    func releaseOldestListing() {
        state.withLock { $0.heldListings.isEmpty ? nil : $0.heldListings.removeFirst() }?.resume()
    }

    func releaseListings() {
        let held = state.withLock { state in
            defer { state.heldListings = [] }
            state.holdsListings = false
            return state.heldListings
        }
        for listing in held { listing.resume() }
    }

    func setResumeMode(_ mode: String?, beneath: String? = nil) {
        state.withLock { ($0.resumeMode, $0.resumeModeBeneath) = (mode, beneath) }
    }

    var resumeFolders: [URL] { state.withLock { $0.resumeFolders } }

    func setModeInEffect(_ mode: String?) { state.withLock { $0.modeInEffect = mode } }

    func modeInEffect(of sessionID: String, in folder: URL, runFolder: URL) async -> String? { state.withLock { $0.modeInEffect } }

    /// What `defaultsInEffect(model:)` answers, by the model it is asked with; nil for any other.
    func setInEffect(_ answers: [String?: SessionDefaults]) { state.withLock { $0.inEffect = answers } }

    /// The model of each `defaultsInEffect(model:)` call.
    var inEffectModels: [String?] { state.withLock { $0.inEffectModels } }

    /// Each `defaultsInEffect(model:)` takes its answer, then waits for `releaseInEffect()`.
    func holdInEffect() { state.withLock { $0.holdsInEffect = true } }

    var heldInEffect: Int { state.withLock { $0.heldInEffect.count } }

    /// Lets only the last held `defaultsInEffect(model:)` answer; the others stay held.
    func releaseNewestInEffect() {
        state.withLock { $0.heldInEffect.popLast() }?.resume()
    }

    func releaseInEffect() {
        let held = state.withLock { state in
            defer { state.heldInEffect = [] }
            state.holdsInEffect = false
            return state.heldInEffect
        }
        for reading in held { reading.resume() }
    }

    func defaultsInEffect(model: String?) async -> SessionDefaults? {
        let (answer, holds) = state.withLock { state in
            state.inEffectModels.append(model)
            return (state.inEffect[model], state.holdsInEffect)
        }
        if holds {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                let released = state.withLock { state in
                    if state.holdsInEffect { state.heldInEffect.append(waiter) }
                    return !state.holdsInEffect
                }
                if released { waiter.resume() }
            }
        }
        return answer
    }

    func setRecords(_ records: CompanionRecords) { state.withLock { $0.records = records } }

    var recordReadings: Int { state.withLock { $0.recordReadings } }

    /// Takes its answer, then waits at the gate.
    func companionRecords() async -> CompanionRecords {
        let records = state.withLock { state in
            state.recordReadings += 1
            return state.records
        }
        await recordsGate.pass()
        return records
    }

    func setToolServers(_ result: Result<ToolServerList, CatalogRefused>) { state.withLock { $0.serverList = result } }

    func failTurningOn(_ fails: Bool) { state.withLock { $0.failsTurningOn = fails } }

    func turnOnAccountServers(exceptInTerminal: Bool) async throws { if state.withLock({ $0.failsTurningOn }) { throw AgentMissing() } }

    let signIns = SignInScript()
    func signIn(to server: String, in folder: URL, open: @escaping OpenSignInPage) async throws {
        try await signIns.run(server, open)
    }

    /// The folder of each `toolServers(in:)` call.
    var serverFolders: [URL] { state.withLock { $0.serverFolders } }

    func toolServers(in folder: URL) async throws -> ToolServerList {
        noteStart(in: folder)
        let result = state.withLock { state in
            state.serverFolders.append(folder)
            return state.serverList
        }
        await serversGate.pass()
        return try result.get()
    }

    func setState(_ agentState: AgentState) { state.withLock { $0.agentState = agentState } }
    var stateChecks: Int { state.withLock { $0.stateChecks } }

    func state() async -> AgentState {
        let answer = state.withLock { state in
            state.stateChecks += 1
            return state.agentState
        }
        await stateGate.pass()
        return answer
    }

    func setCopyElsewhere(_ isThere: Bool) { state.withLock { $0.hasCopyElsewhere = isThere } }
    var copyChecks: Int { state.withLock { $0.copyChecks } }

    func hasCopyElsewhere() async -> Bool {
        state.withLock { state in
            state.copyChecks += 1
            return state.hasCopyElsewhere
        }
    }

    func setSignInCommand(_ command: CLICommand?) { state.withLock { $0.signInCommand = command } }
    func signInCommand() async -> CLICommand? { state.withLock { $0.signInCommand } }

    func setAdvisory(_ advisory: String?) { state.withLock { $0.advisory = advisory } }

    func setInstallation(_ installation: EngineInstallation?) { state.withLock { $0.installation = installation } }

    func setHistoryDirectories(_ directories: [URL]) { state.withLock { $0.directories = directories } }

    func setHistory(_ entries: [HistoryEntry], of id: String) { state.withLock { $0.history[id] = entries } }

    func setCatalog(_ result: Result<EngineCatalog, CatalogRefused>) { state.withLock { $0.catalog = result } }

    func availability() async -> EngineAvailability { .missing(cliName: descriptor.cliName) }

    private func noteStart(in folder: URL) {
        guard !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return }
        state.withLock { $0.missingFolders.append(folder) }
    }

    func open(_ request: SessionRequest) async throws -> any LiveSession {
        noteStart(in: request.folder)
        let session = AgentsFakeSession(titles: titles)
        if state.withLock({ $0.holdsSends }) { session.sendGate.hold() }
        let id = state.withLock { state in
            state.requests.append(request)
            state.opened.append(session)
            return state.assignedIDs.isEmpty ? nil : state.assignedIDs.removeFirst()
        }
        await openGate.pass()
        if state.withLock({ $0.failsOpens }) { throw AgentMissing() }
        if let id = id ?? request.resumeSessionID ?? request.newSessionID {
            session.emit(.sessionStarted(id: id, model: nil))
        }
        return session
    }

    func sessions(in folders: [URL]) async throws -> [SessionSummary] {
        let holds = state.withLock { state in
            state.listingCalls.append(folders)
            return state.holdsListings
        }
        if holds {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                state.withLock { $0.heldListings.append(waiter) }
            }
        }
        return try state.withLock { state in
            if state.failsListings { throw ListingRefused() }
            return folders.flatMap { folder in
                (state.listed[Self.realPath(folder)] ?? []).map {
                    SessionSummary(id: $0.id, engine: $0.engine, folder: state.answers[folder] ?? folder,
                                   title: $0.title, updatedAt: $0.updatedAt, hasTitle: $0.hasTitle)
                }
            }
        }
    }

    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] {
        await historyGate.pass()
        return state.withLock { state in
            state.historyRequests.append(sessionID)
            return state.history[sessionID] ?? []
        }
    }

    func deleteSession(_ sessionID: String, in folder: URL) async throws {
        state.withLock { state in
            state.deletions.append(sessionID)
            if state.failsListingsAfterDelete { state.failsListings = true }
            for key in state.listed.keys { state.listed[key]?.removeAll { $0.id == sessionID } }
        }
    }

    func canChangeSessions(_ path: String) -> Bool { !path.hasSuffix(".ignored") }

    func historyDirectories(for folder: URL) -> [URL] { state.withLock { $0.directories } }

    func resumeSettings(of sessionID: String, in folder: URL) async -> ResumeSettings? {
        state.withLock { state in
            state.resumeFolders.append(folder)
            return state.resumeMode.map {
                ResumeSettings(permissionMode: $0, previousPermissionMode: state.resumeModeBeneath)
            }
        }
    }

    func advisory() async -> String? { state.withLock { $0.advisory } }

    func installation() async -> EngineInstallation? {
        let installation = state.withLock { $0.installation }
        await installationGate.pass()
        return installation
    }

    /// The calls of `cliChanged()`, held ones included.
    var cliChanges: Int { state.withLock { $0.cliChanges } }

    var trustAnswers: [URL: Bool] { state.withLock { $0.trustAnswers } }

    func setUntrusted(_ folder: URL) { state.withLock { _ = $0.untrusted.insert(folder) } }

    func asksToTrust(_ folder: URL) async -> Bool { state.withLock { $0.untrusted.contains(folder) } }

    func setTrust(_ trusted: Bool, for folder: URL) async {
        state.withLock {
            $0.untrusted.remove(folder)
            $0.trustAnswers[folder] = trusted
        }
    }

    func cliChanged() async {
        state.withLock { $0.cliChanges += 1 }
        await cliChangeGate.pass()
    }

    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { throw CatalogRefused() }

    func catalog(in folder: URL) async throws -> EngineCatalog {
        noteStart(in: folder)
        let result = state.withLock { state in
            state.catalogFolders.append(folder)
            return state.catalog
        }
        await catalogGate.pass()
        return try result.get()
    }
}

extension SessionSwitch {
    /// The session switched to; nil when refused.
    var ref: SessionRef? {
        if case .switched(let ref) = self { ref } else { nil }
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
        await workspace.activityWritten()
        engine.list("agent-1", in: folderA)
        engine.setHistory(Self.editTurn(messageID), of: "agent-1")
        workspace.terminateAllNow()

        let reloaded = makeWorkspace([engine])
        await reloaded.refresh()
        #expect(reloaded.sessions[project.id]?.map(\.ref) == [ref])
        let again = await reloaded.controller(for: ref)
        #expect(engine.historyRequests == ["agent-1"])
        #expect(again.request.resumeSessionID == "agent-1")
        #expect(again.request.model == "chosen-model")
        #expect(again.model.tasks.map(\.id) == ["t1"])
        #expect(again.model.turns.map(\.userMessageID) == [messageID])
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

        let new = try #require(workspace.changeEngine(of: old, to: .otherFake, model: "b-model").ref)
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
        #expect(workspace.changeEngine(of: new, to: .fake, model: "a-model") == .refused(Self.hasMessages))
        #expect(workspace.selection == new)
        workspace.terminateAllNow()
    }

    private static let hasMessages = "This session already has messages. Start a new session to use another agent."

    @Test func refusedSwitchesSayWhy() async throws {
        let first = AgentsFakeEngine(id: .fake, displayName: "A")
        let second = AgentsFakeEngine(id: .otherFake, displayName: "B")
        first.list("saved", in: folderA)
        let workspace = makeWorkspace([first, second])
        let project = workspace.addProject(folderA)
        await workspace.refresh()

        let saved = SessionRef(engine: .fake, sessionID: "saved", projectID: project.id)
        #expect(workspace.changeEngine(of: saved, to: .otherFake, model: "m") == .refused(Self.hasMessages))
        _ = await workspace.controller(for: saved)
        #expect(workspace.changeEngine(of: saved, to: .otherFake, model: "m") == .refused(Self.hasMessages))

        let ref = workspace.newSession(in: project.id, engine: .fake)
        workspace.selection = ref
        #expect(workspace.changeEngine(of: ref, to: .fake, model: "m") == .switched(ref))
        #expect(workspace.changeEngine(of: ref, to: EngineID(rawValue: "gone"), model: "m")
            == .refused("That agent is not available."))
        #expect(workspace.changeFolder(of: ref, to: folderA) == .refused("This session is already in a."))
        workspace.renameProject(project.id, to: "My app")
        #expect(workspace.changeFolder(of: ref, to: folderA) == .refused("This session is already in My app."))

        let controller = await workspace.controller(for: ref)
        await waitUntil { first.opened.count == 1 }
        try #require(first.opened.first).emit(.taskStarted(TaskSnapshot(id: "t1", kind: .command, description: "npm",
                                                                        toolCallID: nil, startedAt: nil)))
        await waitUntil { controller.isBusy }
        #expect(workspace.changeEngine(of: ref, to: .otherFake, model: "m")
            == .refused("Wait for the session to finish, then switch."))
        #expect(workspace.selection == ref)
        #expect(second.requests.isEmpty)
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

    @Test func advisoriesAreCollected() async throws {
        let first = AgentsFakeEngine(id: .fake)
        let second = AgentsFakeEngine(id: .otherFake)
        second.setAdvisory("Update B before March.")
        second.setCatalog(.failure(CatalogRefused()))
        let workspace = makeWorkspace([first, second])
        await workspace.refreshCatalogs()
        #expect(workspace.advisories == [.otherFake: "Update B before March."])

        second.setAdvisory(nil)
        await workspace.refreshCatalogs()
        #expect(workspace.advisories.isEmpty)
    }

    @Test func driftIsReadWhenAsked() {
        let recorder = DriftRecorder(file: nil)
        let workspace = Workspace(engines: [AgentsFakeEngine(id: .fake)], storage: storage, drift: recorder)
        recorder.note(engine: .fake, name: "type:new", reason: .unrecognized, cliVersion: "1.0.0")
        #expect(workspace.driftEntries.isEmpty)
        workspace.refreshDrift()
        #expect(workspace.driftEntries.map(\.name) == ["type:new"])
        #expect(makeWorkspace([AgentsFakeEngine(id: .fake)]).driftEntries.isEmpty)
    }

    @Test func installationsAreCollected() async throws {
        let first = AgentsFakeEngine(id: .fake)
        let second = AgentsFakeEngine(id: .otherFake)
        let installed = EngineInstallation(productName: "Agent B", executable: URL(fileURLWithPath: "/opt/b"),
                                           versionOutput: "1.2.3", testedVersion: "1.2.3", homebrewPrefixes: [])
        second.setInstallation(installed)
        second.setCatalog(.failure(CatalogRefused()))
        let workspace = makeWorkspace([first, second])
        #expect(workspace.installations.isEmpty)
        await workspace.refreshCatalogs()
        #expect(workspace.installations == [.otherFake: installed])

        second.setInstallation(nil)
        await workspace.refreshCatalogs()
        #expect(workspace.installations.isEmpty)
    }

    @Test func installationsRefreshWithoutTheCatalogs() async throws {
        func installation(at path: String) -> EngineInstallation {
            EngineInstallation(productName: "Agent A", executable: URL(fileURLWithPath: path), versionOutput: "1.2.4",
                               testedVersion: "1.2.3", homebrewPrefixes: [])
        }
        let engine = AgentsFakeEngine(id: .fake)
        engine.setInstallation(installation(at: "/opt/a"))
        let workspace = makeWorkspace([engine])
        await workspace.refreshCatalogs()
        let catalogReads = engine.catalogFolders.count

        engine.setInstallation(installation(at: "/usr/a"))
        engine.setAdvisory("Update A.")
        await workspace.refreshInstallations()
        #expect(workspace.installations == [.fake: installation(at: "/usr/a")])
        #expect(workspace.advisories == [.fake: "Update A."])
        #expect(engine.catalogFolders.count == catalogReads)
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
