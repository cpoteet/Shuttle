import Foundation
import ShuttleCore

extension EngineID {
    public static let codex = EngineID(rawValue: "codex")
}

// See docs/notes/implementation-notes.md#codex-engine
public struct CodexEngine: AgentEngine {
    public let descriptor = EngineDescriptor(
        id: .codex, displayName: "Codex", cliName: "codex",
        capabilities: EngineCapabilities(
            acceptsInputMidTurn: true, canInterrupt: true, canStopTasks: true, changesModelInPlace: true,
            changesEffortInPlace: true,
            permissionModes: CodexModes.options(profiles: nil, collaborationModes: nil), supportsFastMode: true,
            attachmentKinds: [.image], addsFoldersInPlace: true, reportsBackgroundTasks: true, reportsPlanUsage: true,
            assignsSessionIDs: true, savesCopiesAtOpen: true, canGoBack: true,
            interruptStopsSubagents: true),
        bundledCatalog: EngineCatalog(current: [], more: [], commands: CodexCatalog.commandTable),
        deletedHistoryNote: "It is archived in Codex, where it can be restored.",
        sideChatNote: "It's told to answer only from what was said here. It could still read files, "
            + "but it runs in a read-only sandbox.",
        logo: CodexLogo.logo,
        setup: AgentSetup(installCommand: "brew install --cask codex", signInCommand: "codex login"))

    private let locator: CLILocator
    private let executableOverride: URL?
    private let codexHome: URL
    private let utility: CodexUtility
    private let resumeLimit: Duration
    private let drift: DriftRecorder?
    private let connect: @Sendable (URL) async throws -> CodexConnection
    private let stateLimit: Duration
    private let stateTransport: (@Sendable (URL) throws -> any CodexTransport)?

    static let userCodexHome = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex", isDirectory: true)

    public static var defaultCodexHome: URL {
        guard let path = ProcessInfo.processInfo.environment["CODEX_HOME"], !path.isEmpty else { return userCodexHome }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    public init(locator: CLILocator = .shared, executableOverride: URL? = nil, codexHome: URL = defaultCodexHome,
                drift: DriftRecorder? = nil) {
        self.init(locator: locator, executableOverride: executableOverride, codexHome: codexHome,
                  drift: drift, transport: nil)
    }

    /// `transport` makes the server for a working folder in place of the real `codex`.
    init(locator: CLILocator = .shared, executableOverride: URL? = nil, codexHome: URL = defaultCodexHome,
         idleLimit: Duration = .seconds(60), backgroundIdleLimit: Duration = .seconds(5),
         resumeLimit: Duration = .seconds(3), drift: DriftRecorder? = nil, stateLimit: Duration = .seconds(5),
         transport: (@Sendable (URL) throws -> any CodexTransport)?) {
        self.locator = locator
        self.drift = drift
        drift?.learn(CodexWireDrift.knownNames, of: .codex)
        self.executableOverride = executableOverride
        self.codexHome = codexHome
        self.resumeLimit = resumeLimit
        self.stateLimit = stateLimit
        stateTransport = transport
        let connect: @Sendable (URL) async throws -> CodexConnection = { folder in
            if let transport { return CodexConnection(transport: try transport(folder)) }
            guard let executable = await Self.executable(executableOverride, locator) else {
                throw CodexError.cliMissing
            }
            let environment = Self.serverEnvironment(await locator.environment(), codexHome: codexHome)
            return CodexConnection(transport: try ProcessTransport(executable: executable, environment: environment,
                                                                   folder: folder))
        }
        self.connect = connect
        utility = CodexUtility(idleLimit: idleLimit, backgroundIdleLimit: backgroundIdleLimit) {
            try await connect(FileManager.default.homeDirectoryForCurrentUser)
        }
    }

    /// For the sessions of an agent that can't work the Mac's apps by itself.
    public var appControl: any AppControl {
        CodexAppControl(codexHome: codexHome, isInstalled: { [executableOverride, locator] in
            await Self.executable(executableOverride, locator) != nil
        }, connect: { [connect] in try await connect(FileManager.default.homeDirectoryForCurrentUser) })
    }

    private static func executable(_ override: URL?, _ locator: CLILocator) async -> URL? {
        if let override { return override }
        return await locator.locate("codex")
    }

    static func serverEnvironment(_ host: [String: String], codexHome: URL) -> [String: String] {
        let foreign = ["CLAUDE", "ANTHROPIC", "MCP_", "CODEX_", "OPENAI_"]
        var environment = host.filter { entry in !foreign.contains { entry.key.hasPrefix($0) } }
        if codexHome.standardizedFileURL.path != userCodexHome.standardizedFileURL.path {
            environment["CODEX_HOME"] = codexHome.path
        }
        return environment
    }

    public func availability() async -> EngineAvailability {
        guard let executable = await Self.executable(executableOverride, locator) else {
            return .missing(cliName: descriptor.cliName)
        }
        return .installed(executable: executable)
    }

    public func installation() async -> EngineInstallation? {
        guard let executable = await Self.executable(executableOverride, locator) else { return nil }
        let environment = Self.serverEnvironment(await locator.environment(), codexHome: codexHome)
        return EngineInstallation(productName: "Codex", executable: executable,
                                  versionOutput: await CLIVersion.output(of: executable, environment: environment),
                                  versionPrefix: "codex-cli ", testedVersion: CodexTestedVersion.version)
    }

    // See docs/notes/implementation-notes.md#agent-states-and-setup
    public func state() async -> AgentState {
        guard let executable = await Self.executable(executableOverride, locator) else { return .notInstalled }
        let environment = Self.serverEnvironment(ProcessInfo.processInfo.environment, codexHome: codexHome)
        let status = CLICommand(executable: executable, arguments: ["login", "status"], environment: environment)
        if await CLIProbe.run(status, limit: stateLimit)?.status == 0 { return .ready }
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let transport = try? stateTransport.map({ try $0(home) })
            ?? ProcessTransport(executable: executable, environment: environment, folder: home) else { return .unknown }
        return await CodexSignInState.read(through: CodexConnection(transport: transport), within: stateLimit)
    }

    public func signInCommand() async -> CLICommand? {
        guard let executable = await Self.executable(executableOverride, locator) else { return nil }
        let environment = Self.serverEnvironment(await locator.environment(), codexHome: codexHome)
        return CLICommand(executable: executable, arguments: ["login"], environment: environment)
    }

    public func hasCopyElsewhere() async -> Bool { locator.copyElsewhere(descriptor.cliName) != nil }

    public func open(_ request: SessionRequest) async throws -> any LiveSession {
        var request = CodexNoFolder.request(request)
        var lastTurn: String?
        if request.resumeSessionID == nil, let copied = request.copiedSessionID, let message = request.copyEndsBefore {
            lastTurn = try CodexTurns.last(before: message, in: try await utility.turns(of: copied))
            if lastTurn == nil { request.copiedSessionID = nil }
        }
        var resume: CodexResume?
        if let id = request.resumeSessionID ?? request.copiedSessionID, CodexModes.needsLastSettings(request) {
            do {
                resume = try await utility.resume(of: id, in: request.runFolder)
                resume?.shownSandbox = request.shownPermissionMode.flatMap {
                    CodexModes.sandboxType(ofMode: $0, beneath: request.previousPermissionMode)
                }
            } catch let error as CodexError where [.closed, .timedOut].contains(error) || error.isRejection {
                // Opened anyway, the thread could come back with more access than was shown.
                throw CodexError.lastModeUnread(reason: error.localizedDescription)
            }
        }
        return try await CodexLiveSession.open(request, resume: resume, copyEndsWith: lastTurn,
                                               connection: try await connect(request.runFolder),
                                               scratch: scratch, drift: drift)
    }

    // See docs/notes/implementation-notes.md#codex-resume-mode
    public func resumeSettings(of sessionID: String, in folder: URL) async -> ResumeSettings? {
        let (answers, continuation) = AsyncStream.makeStream(of: ResumeSettings?.self)
        // Not a task group: a request can't be cancelled, and the group would wait for it.
        Task { [utility] in continuation.yield(try? await utility.resume(of: sessionID, in: folder).shown) }
        let timer = Task { [resumeLimit] in
            try? await Task.sleep(for: resumeLimit)
            continuation.yield(nil)
        }
        defer { timer.cancel() }
        for await answer in answers { return answer }
        return nil
    }

    // See docs/notes/implementation-notes.md#context-of-a-saved-session
    public func savedContextUsage(of sessionID: String, in folder: URL, runFolder: URL,
                                  model: String?) async -> ContextUsage? {
        try? await utility.contextUsage(of: sessionID, for: model)
    }

    public func modeOption(for id: String) -> PermissionModeOption? { CodexModes.option(for: id) }

    public func defaultsInEffect(model: String?) async -> SessionDefaults? {
        try? await scratch.defaultsInEffect(model: model)
    }

    private var scratch: CodexScratchThread {
        CodexScratchThread { [connect] in try await connect(FileManager.default.homeDirectoryForCurrentUser) }
    }

    public func cliChanged() async { await utility.cliChanged() }

    public func toolServers(in folder: URL) async throws -> ToolServerList {
        ToolServerList(servers: try await utility.toolServers(in: folder))
    }

    public func signIn(to server: String, in folder: URL, open: @escaping OpenSignInPage) async throws {
        try await utility.signIn(to: server, open: open)
    }

    // MARK: - History

    // See docs/notes/implementation-notes.md#codex-history
    public func sessions(in folders: [URL]) async throws -> [SessionSummary] {
        let threads = Self.merged(try await utility.threads(in: folders).compactMap(Listed.init))
        return folders.flatMap { folder in
            let place = Place(folder.path)
            return threads.filter { $0.place.isSame(as: place) }.map { thread in
                SessionSummary(id: thread.id, engine: .codex, folder: folder, title: thread.title,
                               updatedAt: thread.updatedAt, hasTitle: thread.hasName)
            }
        }
    }

    // See docs/notes/implementation-notes.md#codex-history
    /// One entry for each thread, in the order given: its newest one with the title of its oldest.
    private static func merged(_ threads: [Listed]) -> [Listed] {
        let titles = Dictionary(threads.map { ($0.id, $0.title) }) { $1 }
        var seen: Set<String> = []
        return threads.filter { seen.insert($0.id).inserted }.map { thread in
            var thread = thread
            thread.title = titles[thread.id] ?? thread.title
            return thread
        }
    }

    /// A folder by its path and by what its links lead to.
    private struct Place {
        let path: String
        let resolved: String

        init(_ path: String) {
            self.path = URL(fileURLWithPath: path).standardizedFileURL.path
            resolved = CodexModes.resolved(path)
        }

        func isSame(as other: Place) -> Bool { path == other.path || resolved == other.resolved }
    }

    private struct Listed {
        let id: String
        let place: Place
        var title: String
        let updatedAt: Date
        let hasName: Bool

        init?(_ thread: JSONValue) {
            guard let id = thread["id"]?.stringValue, let cwd = thread["cwd"]?.stringValue else { return nil }
            self.id = id
            place = Place(cwd)
            title = CodexEngine.title(of: thread)
            hasName = thread["name"]?.stringValue?.contains { !$0.isWhitespace } ?? false
            updatedAt = thread["updatedAt"]?.numberValue.map(Date.init(timeIntervalSince1970:)) ?? .distantPast
        }
    }

    private static func title(of thread: JSONValue) -> String {
        for text in [thread["name"]?.stringValue, thread["preview"]?.stringValue] {
            let line = text?.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first
            if let line { return String(line.prefix(80)) }
        }
        return "New session"
    }

    public func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] {
        let turns = try await utility.turns(of: sessionID)
        let subagents = await withTaskGroup(of: (String, [JSONValue]?).self) { group in
            for thread in CodexEventMapper.subagentThreads(in: turns) {
                group.addTask { [utility] in (thread, try? await utility.turns(of: thread)) }
            }
            return await group.reduce(into: [String: [JSONValue]]()) { $0[$1.0] = $1.1 }
        }
        return CodexEventMapper.historyEntries(turns: turns, subagents: subagents)
    }

    public func deleteSession(_ sessionID: String, in folder: URL) async throws {
        try await utility.archive(sessionID)
    }

    public func historyDirectories(for folder: URL) -> [URL] {
        ["sessions", "archived_sessions"].map { codexHome.appendingPathComponent($0, isDirectory: true) }
    }

    public func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] {
        guard case .conversation(let threadID) = output else { throw CodexError.noTranscript }
        return CodexEventMapper.historyEntries(turns: try await utility.turns(of: threadID))
    }

    public func catalog(in folder: URL) async throws -> EngineCatalog {
        let lists = try await utility.lists(for: folder)
        // Without the skills the catalog would replace the folder's saved commands with the table alone.
        guard lists.skills != nil, let catalog = lists.catalog() else { throw CodexError.catalogUnavailable }
        return catalog
    }
}
