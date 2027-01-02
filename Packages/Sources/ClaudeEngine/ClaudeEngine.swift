import Foundation
import ShuttleCore

public enum ClaudeEngineError: Error, Equatable, LocalizedError {
    case cliMissing
    case sessionNotRunning
    case writeFailed(String)
    case controlRejected(String)
    case controlTimedOut
    case sessionNotFound(String)
    case noTranscript
    case transcriptUnreadable(String)
    case catalogUnavailable
    case messageNotFound

    public var errorDescription: String? {
        switch self {
        case .cliMissing:
            "Claude Code was not found in Homebrew. Run “brew install --cask claude-code@latest”, then try again."
        case .sessionNotRunning: "Claude Code is no longer running in this session."
        case .writeFailed(let detail): "The message could not be sent to Claude Code: \(detail)"
        case .controlRejected(let detail): "Claude Code did not accept the request: \(detail)"
        case .controlTimedOut: "Claude Code did not answer the request in time."
        case .sessionNotFound: "This session's history was not found."
        case .noTranscript: "This task's output is a log, not a transcript."
        case .transcriptUnreadable(let name): "This task's transcript could not be read (\(name))."
        case .catalogUnavailable: "Claude Code did not list its models and commands."
        case .messageNotFound: "This message was not found in the session's saved history."
        }
    }
}

extension EngineID {
    public static let claude = EngineID(rawValue: "claude")
}

// See docs/notes/implementation-notes.md#one-process-per-session
public struct ClaudeEngine: AgentEngine {
    public let descriptor = EngineDescriptor(
        id: .claude, displayName: "Claude Code", cliName: "claude",
        capabilities: EngineCapabilities(
            acceptsInputMidTurn: true, canInterrupt: true, canStopTasks: true,
            changesModelInPlace: true, changesEffortInPlace: true,
            permissionModes: [
                PermissionModeOption(id: "default", name: "Manual", summary: "Asks before edits and most commands"),
                PermissionModeOption(id: "acceptEdits", name: "Accept edits",
                                     summary: "Edits project files without asking"),
                PermissionModeOption(id: "plan", name: "Plan", summary: "Explores and proposes a plan before editing"),
                PermissionModeOption(id: "auto", name: "Auto", summary: "A safety check reviews each action"),
                PermissionModeOption(id: "bypassPermissions", name: "Bypass permissions",
                                     summary: "Runs everything without asking"),
            ], modesWithoutAsking: ["bypassPermissions"],
            supportsFastMode: true, attachmentKinds: [.image, .document, .file], addsFoldersInPlace: true,
            opensAhead: true, canSendNow: true,
            hasSubSessions: true, canGoBack: true, canBeGivenMacApps: true),
        bundledCatalog: ClaudeBundledCatalog.catalog, usagePageURL: URL(string: "https://claude.ai/settings/usage"),
        companionApp: CompanionApp(name: "Claude Desktop", sessionLinkPrefix: "claude://resume?session="),
        sideChatNote: "It knows what was said here, but can't open files or run anything.", logo: ClaudeLogo.logo,
        setup: AgentSetup(installCommand: "brew install --cask claude-code@latest", signInCommand: "claude auth login"))

    private let locator: CLILocator
    private let executableOverride: URL?
    private let extraArguments: [String]
    private let extraEnvironment: [String: String]
    private let projectsRoot: URL
    private let canonicalProjectsRoot: String
    private let tasksRoot: URL
    let desktopSessions: ClaudeDesktopSessions
    private let trash: @Sendable (URL) throws -> Void
    private let drift: DriftRecorder?
    private let runningSessions: ClaudeRunningSessions
    private let folderModes = ClaudeFolderModes()
    private let savedContext = ClaudeSavedContext()
    private let unwanted = ClaudeUnwantedConnectors()
    private let connectorLimit: Duration
    private let settingsFile: URL
    private let managedSettings: URL
    private let stateLimit: Duration
    private let terminal: ClaudeTerminalSetting
    private let trust: ClaudeFolderTrust
    private let appControl: (any AppControl)?

    public static let defaultSessionsRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/sessions", isDirectory: true)
    public static let defaultSettingsFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/settings.json")
    public static let defaultManagedSettings = URL(
        fileURLWithPath: "/Library/Application Support/ClaudeCode/managed-settings.json")
    public static let defaultStateFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude.json")
    public static let defaultProjectsRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/projects", isDirectory: true)
    public static let defaultTasksRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/tasks", isDirectory: true)
    public static let defaultDesktopSessionsRoot = ClaudeDesktopSessions.defaultRoot

    /// The overrides are for tests; `cache` is not. `extraEnvironment` wins over the spawn environment.
    public init(locator: CLILocator = .shared, executableOverride: URL? = nil, stateFile: URL = defaultStateFile,
                extraArguments: [String] = [],
                extraEnvironment: [String: String] = [:], projectsRoot: URL = defaultProjectsRoot,
                tasksRoot: URL = defaultTasksRoot, desktopSessionsRoot: URL = defaultDesktopSessionsRoot,
                cache: URL? = nil, drift: DriftRecorder? = nil,
                trash: @escaping @Sendable (URL) throws -> Void = {
                    try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
                }, sessionsRoot: URL = defaultSessionsRoot, connectorLimit: Duration = .seconds(3),
                settingsFile: URL = defaultSettingsFile, managedSettings: URL = defaultManagedSettings,
                stateLimit: Duration = .seconds(5), home: URL? = nil, appControl: (any AppControl)? = nil) {
        self.appControl = appControl
        self.managedSettings = managedSettings
        self.stateLimit = stateLimit
        self.settingsFile = settingsFile
        trust = ClaudeFolderTrust(stateFile: stateFile, userSettings: settingsFile,
                                  answersFile: cache?.appending(path: "trusted-folders.json"))
        terminal = ClaudeTerminalSetting(home: home ?? FileManager.default.homeDirectoryForCurrentUser)
        self.connectorLimit = connectorLimit
        self.locator = locator
        self.executableOverride = executableOverride
        self.extraArguments = extraArguments
        self.extraEnvironment = extraEnvironment
        self.projectsRoot = projectsRoot
        canonicalProjectsRoot = HistoryWatcher.canonicalPath(projectsRoot)
        self.tasksRoot = tasksRoot
        desktopSessions = ClaudeDesktopSessions(root: desktopSessionsRoot,
                                                cache: cache?.appending(path: "desktop-sessions.json"))
        self.drift = drift
        drift?.learn(ClaudeWireDrift.handled.union(ClaudeWireDrift.ignored), of: .claude)
        self.trash = trash
        runningSessions = ClaudeRunningSessions(root: sessionsRoot)
    }

    public func hasProcess(for sessionID: String) async -> Bool? { runningSessions.hasProcess(for: sessionID) }

    public func appControlState() async -> AppControlState? { await appControl?.state() }

    public func asksToTrust(_ folder: URL) async -> Bool { trust.asks(about: folder) }

    public func setTrust(_ trusted: Bool, for folder: URL) async {
        trust.answer(trusted, for: folder)
        await folderModes.forget()
    }

    public func availability() async -> EngineAvailability {
        if let executableOverride { return .installed(executable: executableOverride) }
        if let found = await locator.locate(descriptor.cliName) { return .installed(executable: found) }
        return .missing(cliName: descriptor.cliName)
    }

    public func open(_ request: SessionRequest) async throws -> any LiveSession {
        var request = request
        var cut: String?
        if request.resumeSessionID == nil, let copied = request.copiedSessionID, let message = request.copyEndsBefore {
            cut = try cutPoint(before: message, in: copied, folder: request.folder)
            if cut == nil { request.copiedSessionID = nil }
        }
        return try await launchWithoutUnwanted(request, copyEndsAt: cut)
    }

    // See docs/notes/implementation-notes.md#tool-servers
    /// A connector nobody has seen can't be denied ahead, so one that turns up unasked costs a second launch.
    private func launchWithoutUnwanted(_ request: SessionRequest, copyEndsAt cut: String?) async throws
        -> ClaudeLiveSession {
        let session = try await launch(request, purpose: .session, copyEndsAt: cut)
        let servers = ClaudeServerChoices(request)
        guard servers.wantsConnectors else { return session }
        let extra = await session.connectorNames(within: connectorLimit).filter(servers.isUnwanted)
        guard !extra.isEmpty else { return session }
        unwanted.note(extra)
        await session.close()
        let second = try await launch(request, purpose: .session, copyEndsAt: cut)
        // Until they are named, the first message would go out as if there were none.
        _ = await second.connectorNames(within: connectorLimit)
        return second
    }

    /// The last line a copy keeps; nil when nothing was said before the message.
    private func cutPoint(before message: UUID, in sessionID: String, folder: URL) throws -> String? {
        let file = try newestFile(of: sessionID, in: folder)
        switch ClaudeCutPoint.find(before: message, in: try Data(contentsOf: file, options: .mappedIfSafe)) {
        case .after(let line): return line
        case .start: return nil
        case .unknown: throw ClaudeEngineError.messageNotFound
        }
    }

    /// The menu leaves `dontAsk` out, but the user's config can start a session in it.
    public func modeOption(for id: String) -> PermissionModeOption? {
        if id == "dontAsk" {
            return PermissionModeOption(id: id, name: "Don’t ask", summary: "Denies anything that would need approval",
                                        isReportedOnly: true)
        }
        return descriptor.capabilities.permissionModes.first { $0.id == id }
    }

    // See docs/notes/implementation-notes.md#cli-version-warning
    public func advisory() async -> String? {
        guard let installation = await installation() else { return nil }
        return ClaudeVersion.advisory(for: installation.version, updateCommand: installation.updateCommand)
    }

    public func installation() async -> EngineInstallation? {
        guard case .installed(let executable) = await availability() else { return nil }
        let environment = await locator.environment().merging(extraEnvironment) { _, extra in extra }
        return EngineInstallation(productName: ClaudeVersion.productName, executable: executable,
                                  versionOutput: await CLIVersion.output(of: executable, environment: environment),
                                  testedVersion: ClaudeTestedVersion.version)
    }

    // See docs/notes/implementation-notes.md#agent-states-and-setup
    public func state() async -> AgentState {
        guard case .installed(let executable) = await availability() else { return .notInstalled }
        let environment = ProcessInfo.processInfo.environment.merging(extraEnvironment) { _, extra in extra }
        let command = CLICommand(executable: executable, arguments: ["auth", "status"], environment: environment)
        return ClaudeSignInState.state(answer: await CLIProbe.run(command, limit: stateLimit)?.output,
                                       environment: environment, settings: [settingsFile, managedSettings])
    }

    public func signInCommand() async -> CLICommand? {
        guard case .installed(let executable) = await availability() else { return nil }
        let environment = await locator.environment().merging(extraEnvironment) { _, extra in extra }
        return CLICommand(executable: executable, arguments: ["auth", "login"], environment: environment)
    }

    public func hasCopyElsewhere() async -> Bool { locator.copyElsewhere(descriptor.cliName) != nil }

    // See docs/notes/implementation-notes.md#cli-feature-variables
    static func launchEnvironment(_ inherited: [String: String], purpose: ClaudeLiveSession.Purpose,
                                  servers: ClaudeServerChoices) -> [String: String] {
        var environment = inherited
        environment["CLAUDE_CODE_BASH_EDIT_DIFF"] = "1"
        // See docs/notes/implementation-notes.md#publishing-pages
        environment["CLAUDE_CODE_ENTRYPOINT"] = nil
        environment["CLAUDE_CODE_ARTIFACT"] = purpose == .servers || purpose == .session && servers.publishes ? "1" : nil
        // See docs/notes/implementation-notes.md#tool-servers
        let fetchesConnectors = purpose == .servers || purpose == .session && servers.wantsConnectors
        environment["ENABLE_CLAUDEAI_MCP_SERVERS"] = fetchesConnectors ? nil : "false"
        return environment
    }

    private func launch(_ request: SessionRequest, purpose: ClaudeLiveSession.Purpose,
                        copyEndsAt cut: String? = nil) async throws
        -> ClaudeLiveSession {
        guard case .installed(let executable) = await availability() else { throw ClaudeEngineError.cliMissing }
        let servers = ClaudeServerChoices(request, alsoDenied: unwanted.names)
        var environment = Self.launchEnvironment(await locator.environment(), purpose: purpose, servers: servers)
        let familyRole = ClaudeArguments.familyRole(of: request, purpose: purpose)
        // See docs/notes/implementation-notes.md#shuttles-tools
        let apps = request.usesMacApps && purpose == .session ? appControl : nil
        if familyRole != nil || apps != nil { environment["CLAUDE_CODE_SDK_MCP_TOOL_IDLE_TIMEOUT"] = "0" }
        environment.merge(extraEnvironment) { _, extra in extra }
        // An empty resume id counts as none, as in `ClaudeArguments`; the CLI's own ids are lowercase.
        let resuming = !(request.resumeSessionID ?? "").isEmpty
        let requested = (request.newSessionID ?? "").isEmpty ? nil : request.newSessionID
        let newSessionID = resuming ? nil : requested ?? UUID().uuidString.lowercased()
        let arguments = ClaudeArguments.build(request, purpose: purpose, newSessionID: newSessionID,
                                              copyEndsAt: cut, servers: servers,
                                              usesOwnSettingsOnly: request.hasNoFolder
                                                  || !trust.isTrusted(request.runFolder),
                                              extra: extraArguments)
        return try ClaudeLiveSession(executable: executable, arguments: arguments, environment: environment,
                                     folder: request.runFolder, initializes: true, fastMode: request.fastMode,
                                     purpose: purpose,
                                     projectDirectory: ClaudeProjectDirectory.projectDirectory(for: request.folder,
                                                                                               root: projectsRoot),
                                     launchedFolders: request.extraFolders, drift: drift,
                                     hasNoFolder: request.hasNoFolder, familyRole: familyRole, appControl: apps,
                                     sessionsRoot: runningSessions.root,
                                     localSession: desktopSessions.sessionID(forLocal:),
                                     savedHistory: { [self] in
                                         (newSessionID ?? request.resumeSessionID)
                                             .flatMap { try? newestFile(of: $0, in: request.folder) }
                                             .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
                                     })
    }

    public func sessions(in folders: [URL]) async throws -> [SessionSummary] {
        let directories = ClaudeProjectDirectory.subdirectories(of: projectsRoot)
        return folders.flatMap { folder in
            ClaudeHistoryReader.sessions(from: ClaudeProjectDirectory.sessionFiles(for: folder, among: directories),
                                         folder: folder)
        }
    }

    public func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] {
        let newest = try newestFile(of: sessionID, in: folder)
        return ClaudeHistoryReader.entries(from: try Data(contentsOf: newest, options: .mappedIfSafe), folder: folder,
                                           storedChecklist: ClaudeChecklistStore.read(sessionID: sessionID,
                                                                                      root: tasksRoot),
                                           startedBy: desktopSessions.parent(ofSession: sessionID),
                                           localSession: desktopSessions.sessionID(forLocal:))
            + ClaudeSubagentGit.events(in: newest.deletingPathExtension().appendingPathComponent("subagents"))
                .map(HistoryEntry.event)
    }

    // See docs/notes/implementation-notes.md#deleting-a-session
    public func deleteSession(_ sessionID: String, in folder: URL) async throws {
        for file in try sessionFiles(sessionID, in: folder) {
            let sessionFolder = file.deletingPathExtension()
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: sessionFolder.path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                try trash(sessionFolder)
            }
            try trash(file)
        }
    }

    public func historyDirectories(for folder: URL) -> [URL] {
        let directories = ClaudeProjectDirectory.directories(for: folder, root: projectsRoot)
        guard directories.isEmpty else { return directories }
        // See docs/notes/implementation-notes.md#refreshing-the-sidebar
        return [projectsRoot, ClaudeProjectDirectory.projectDirectory(for: folder, root: projectsRoot)]
    }

    /// Sessions are `<directory>/<id>.jsonl`; subagents write further down.
    public func canChangeSessions(_ path: String) -> Bool {
        guard path.hasPrefix(canonicalProjectsRoot + "/") else { return true }
        return path.dropFirst(canonicalProjectsRoot.count + 1).split(separator: "/").count <= 2
    }

    public func companionRecords() async -> CompanionRecords { desktopSessions.records() }

    public func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] {
        guard case .transcript(let url) = output else { throw ClaudeEngineError.noTranscript }
        guard let data = try? Data(contentsOf: url) else {
            throw ClaudeEngineError.transcriptUnreadable(url.lastPathComponent)
        }
        return ClaudeHistoryReader.transcriptEntries(from: data)
    }

    // See docs/notes/implementation-notes.md#catalog-from-initialize
    public func catalog(in folder: URL) async throws -> EngineCatalog {
        let session = try await launch(SessionRequest(folder: folder), purpose: .catalog)
        let catalog = await session.reportedCatalog(within: .seconds(30))
        await session.close()
        guard let catalog else { throw ClaudeEngineError.catalogUnavailable }
        return catalog
    }

    // See docs/notes/implementation-notes.md#tool-servers
    public func toolServers(in folder: URL) async throws -> ToolServerList {
        let session = try await launch(SessionRequest(folder: folder), purpose: .servers)
        do {
            let list = try await session.settledServers(within: .seconds(10), connectorsNamedWithin: connectorLimit)
            await session.close()
            return list
        } catch {
            await session.close()
            throw error
        }
    }

    public func signIn(to server: String, in folder: URL, open: @escaping OpenSignInPage) async throws {
        let session = try await launch(SessionRequest(folder: folder), purpose: .servers)
        do {
            _ = try await session.settledServers(within: .seconds(10), connectorsNamedWithin: connectorLimit)
            try await session.signIn(to: server, open: open)
            await session.close()
        } catch {
            await session.close()
            throw error
        }
    }

    public func turnOnAccountServers(exceptInTerminal: Bool) async throws {
        if exceptInTerminal {
            guard try ClaudeConnectorSetting.canRemove(from: settingsFile) else { throw ClaudeConnectorSetting.NotThere() }
            try terminal.keepConnectorsOut()
        }
        try ClaudeConnectorSetting.remove(from: settingsFile)
    }

    public func terminalStartupFile() -> URL? { terminal.startupFile() }

    // See docs/notes/implementation-notes.md#starting-from-the-users-settings
    public func defaultsInEffect(model: String?) async -> SessionDefaults? {
        let request = SessionRequest(folder: FileManager.default.homeDirectoryForCurrentUser, model: model)
        guard let session = try? await launch(request, purpose: .defaults) else { return nil }
        let defaults = await session.reportedDefaults(within: .seconds(30))
        await session.close()
        return defaults
    }

    // See docs/notes/implementation-notes.md#the-mode-of-a-saved-claude-session
    public func modeInEffect(of sessionID: String, in folder: URL, runFolder: URL) async -> String? {
        guard lastMode(of: sessionID, in: folder) != ClaudeArguments.plan else {
            var request = SessionRequest(folder: folder, resumeSessionID: sessionID)
            if runFolder != folder { request.standInFolder = runFolder }
            return await startingMode(of: request)
        }
        return await folderModes.mode(in: runFolder) { await startingMode(of: SessionRequest(folder: runFolder)) }
    }

    private func startingMode(of request: SessionRequest) async -> String? {
        guard let session = try? await launch(request, purpose: .mode) else { return nil }
        let mode = await session.reportedMode(within: .seconds(10))
        await session.close()
        return mode
    }

    private func lastMode(of sessionID: String, in folder: URL) -> String? {
        guard let newest = try? newestFile(of: sessionID, in: folder),
              let data = try? Data(contentsOf: newest, options: .mappedIfSafe) else { return nil }
        return ClaudeLastMode.read(from: data)
    }

    // See docs/notes/implementation-notes.md#context-of-a-saved-session
    public func savedContextUsage(of sessionID: String, in folder: URL, runFolder: URL,
                                  model: String?) async -> ContextUsage? {
        guard let stamp = try? savedFiles(sessionID, in: folder).max(by: { $0.modified < $1.modified })?.stamp else {
            return nil
        }
        return await savedContext.usage(of: sessionID, model: model, stamp: stamp) {
            var request = SessionRequest(folder: folder, model: model, copiedSessionID: sessionID)
            if runFolder != folder { request.standInFolder = runFolder }
            return try? await launch(request, purpose: .context)
        }
    }

    public func cliChanged() async {
        await folderModes.forget()
        await savedContext.forget()
    }

    private func sessionFiles(_ sessionID: String, in folder: URL) throws -> [URL] {
        try savedFiles(sessionID, in: folder).map(\.url)
    }

    /// Every `<id>.jsonl` for the folder; throws when `sessionID` is not a UUID or has no file.
    private func savedFiles(_ sessionID: String, in folder: URL) throws -> [ClaudeProjectDirectory.SessionFile] {
        guard UUID(uuidString: sessionID) != nil else { throw ClaudeEngineError.sessionNotFound(sessionID) }
        let files = ClaudeProjectDirectory.sessionFiles(for: folder, root: projectsRoot).filter { $0.id == sessionID }
        guard !files.isEmpty else { throw ClaudeEngineError.sessionNotFound(sessionID) }
        return files
    }

    private func newestFile(of sessionID: String, in folder: URL) throws -> URL {
        let files = try sessionFiles(sessionID, in: folder)
        return files.max { modified($0) < modified($1) } ?? files[0]
    }

    private func modified(_ file: URL) -> Date {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}
