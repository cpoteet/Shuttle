import Foundation
import ShuttleCore

extension EngineID {
    public static let codex = EngineID(rawValue: "codex")
}

// See docs/notes/implementation-notes.md#codex-engine
public struct CodexEngine: AgentEngine {
    public let descriptor = EngineDescriptor(
        id: .codex, displayName: "OpenAI", cliName: "codex",
        capabilities: EngineCapabilities(
            acceptsInputMidTurn: true, canInterrupt: true, canStopTasks: true, changesModelInPlace: true,
            changesEffortInPlace: true, canUndoFiles: true,
            permissionModes: CodexModes.options(profiles: nil, collaborationModes: nil), supportsFastMode: true,
            attachmentKinds: [.image], addsFoldersInPlace: true, reportsBackgroundTasks: true, reportsPlanUsage: true,
            assignsSessionIDs: true),
        bundledCatalog: EngineCatalog(current: [], more: [], commands: CodexCatalog.commandTable),
        deletedHistoryNote: "It is archived in Codex, where it can be restored.")

    private let locator: CLILocator
    private let executableOverride: URL?
    private let codexHome: URL
    private let utility: CodexUtility
    private let connect: @Sendable (URL) async throws -> CodexConnection

    static let userCodexHome = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex", isDirectory: true)

    public static var defaultCodexHome: URL {
        guard let path = ProcessInfo.processInfo.environment["CODEX_HOME"], !path.isEmpty else { return userCodexHome }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    public init(locator: CLILocator = .shared, executableOverride: URL? = nil, codexHome: URL = defaultCodexHome) {
        self.init(locator: locator, executableOverride: executableOverride, codexHome: codexHome,
                  idleLimit: .seconds(60), transport: nil)
    }

    /// `transport` makes the server for a working folder in place of the real `codex`.
    init(locator: CLILocator = .shared, executableOverride: URL? = nil, codexHome: URL = defaultCodexHome,
         idleLimit: Duration = .seconds(60), transport: (@Sendable (URL) throws -> any CodexTransport)?) {
        self.locator = locator
        self.executableOverride = executableOverride
        self.codexHome = codexHome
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
        utility = CodexUtility(idleLimit: idleLimit) {
            try await connect(FileManager.default.homeDirectoryForCurrentUser)
        }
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

    public func open(_ request: SessionRequest) async throws -> any LiveSession {
        try await CodexLiveSession.open(request, connection: try await connect(request.folder))
    }

    // MARK: - History

    // See docs/notes/implementation-notes.md#codex-history
    public func sessions(in folder: URL) async -> [SessionSummary] {
        let threads = (try? await utility.threads(in: folder)) ?? []
        return threads.compactMap { thread in
            guard let id = thread["id"]?.stringValue else { return nil }
            let updatedAt = thread["updatedAt"]?.numberValue.map(Date.init(timeIntervalSince1970:))
            return SessionSummary(id: id, engine: .codex, folder: folder, title: Self.title(of: thread),
                                  updatedAt: updatedAt ?? .distantPast)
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
        CodexEventMapper.historyEntries(turns: try await utility.turns(of: sessionID))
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
