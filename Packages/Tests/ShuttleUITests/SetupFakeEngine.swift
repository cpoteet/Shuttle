import Foundation
import ShuttleCore
import Synchronization

/// An agent whose state the test sets; its sessions open and say nothing.
final class SetupFakeEngine: AgentEngine {
    private struct State {
        var agentState: AgentState
        var advisory: String?
        var installation: EngineInstallation?
        var hasCopyElsewhere = false
    }

    private final class Session: LiveSession {
        let events: AsyncStream<EngineEvent>
        private let continuation: AsyncStream<EngineEvent>.Continuation

        init() { (events, continuation) = AsyncStream.makeStream() }
        func send(_ input: UserInput) async throws {}
        func perform(_ control: SessionControl) async throws {}
        func respond(to requestID: String, with decision: ApprovalDecision) async throws {}
        func close() async { terminateNow() }
        func terminateNow() {
            continuation.yield(.ended(exitCode: 0))
            continuation.finish()
        }
    }

    let descriptor: EngineDescriptor
    private let state: Mutex<State>

    init(_ id: String, name: String, _ agentState: AgentState) {
        descriptor = EngineDescriptor(
            id: EngineID(rawValue: id), displayName: name, cliName: id,
            capabilities: EngineCapabilities(acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                                             changesModelInPlace: false, changesEffortInPlace: false, permissionModes: [],
                                             supportsFastMode: true, attachmentKinds: [], addsFoldersInPlace: false),
            bundledCatalog: .empty,
            setup: AgentSetup(installCommand: "brew install \(id)", signInCommand: "\(id) login"))
        state = Mutex(State(agentState: agentState))
    }

    func set(_ agentState: AgentState) { state.withLock { $0.agentState = agentState } }
    func setAdvisory(_ advisory: String) { state.withLock { $0.advisory = advisory } }
    func setInstallation(_ installation: EngineInstallation) { state.withLock { $0.installation = installation } }
    func setCopyElsewhere() { state.withLock { $0.hasCopyElsewhere = true } }

    func state() async -> AgentState { state.withLock { $0.agentState } }
    func hasCopyElsewhere() async -> Bool { state.withLock { $0.hasCopyElsewhere } }
    func advisory() async -> String? { state.withLock { $0.advisory } }
    func installation() async -> EngineInstallation? { state.withLock { $0.installation } }
    func availability() async -> EngineAvailability { .missing(cliName: descriptor.cliName) }
    func open(_ request: SessionRequest) async throws -> any LiveSession { Session() }
    func sessions(in folders: [URL]) async throws -> [SessionSummary] { [] }
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] { [] }
    func deleteSession(_ sessionID: String, in folder: URL) async throws {}
    func historyDirectories(for folder: URL) -> [URL] { [] }
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { [] }
    func catalog(in folder: URL) async throws -> EngineCatalog { .empty }
}

/// A workspace with such agents, in a folder that goes with it.
@MainActor
final class SetupWorkspace {
    let one = SetupFakeEngine("one", name: "Agent one", .ready)
    let two = SetupFakeEngine("two", name: "Agent two", .ready)
    let workspace: Workspace
    let storage = FileManager.default.temporaryDirectory
        .appending(path: "shuttle-setup-\(UUID().uuidString)", directoryHint: .isDirectory)

    init(_ first: AgentState, _ second: AgentState, before: (SetupWorkspace) -> Void = { _ in }) async {
        // No wait ever ends, so a busy Mac can't run into the launch's limit.
        workspace = Workspace(engines: [one, two], storage: storage, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        before(self)
        set(first, second)
        await workspace.refreshCatalogs()
    }

    func set(_ first: AgentState, _ second: AgentState) {
        one.set(first)
        two.set(second)
    }

    deinit { try? FileManager.default.removeItem(at: storage) }
}
