import Foundation

public struct EngineID: Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
}

extension EngineID: Codable {
    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct PermissionModeOption: Sendable, Equatable {
    public let id: String
    public let name: String
    public let summary: String
    /// Read back from the agent's config: shown while it is the current mode, not offered as a default.
    public let isReportedOnly: Bool

    public init(id: String, name: String, summary: String, isReportedOnly: Bool = false) {
        self.id = id
        self.name = name
        self.summary = summary
        self.isReportedOnly = isReportedOnly
    }
}

public struct EngineCapabilities: Sendable, Equatable {
    public let acceptsInputMidTurn: Bool
    public let canInterrupt: Bool
    public let canStopTasks: Bool
    public let changesModelInPlace: Bool
    public let changesEffortInPlace: Bool
    /// Offered until the agent reports its own list (`EngineCatalog.permissionModes`).
    public let permissionModes: [PermissionModeOption]
    public let supportsFastMode: Bool
    public let attachmentKinds: Set<Attachment.Kind>
    public let addsFoldersInPlace: Bool
    public let reportsBackgroundTasks: Bool
    public let reportsPlanUsage: Bool
    /// The agent picks the session id; `SessionRequest.newSessionID` is not honored.
    public let assignsSessionIDs: Bool
    /// A copied session is saved when it opens, not with its first message.
    public let savesCopiesAtOpen: Bool
    /// Opening a saved session changes nothing in it, so it may open before a message is sent.
    public let opensAhead: Bool
    /// A message sent mid-turn can wait behind a running command, and `SessionControl.sendNow` gets it read.
    public let canSendNow: Bool
    /// Its sessions can start others and message them.
    public let hasSubSessions: Bool
    /// The mode ids in which the user is never asked, not even about a sub-session.
    public let modesWithoutAsking: Set<String>
    /// `LiveSession.goBack` works.
    public let canGoBack: Bool
    /// `SessionControl.interrupt` also ends the subagents that run in the background.
    public let interruptStopsSubagents: Bool
    /// It can't work the Mac's apps by itself, and the user may have Shuttle give them to a session.
    public let canBeGivenMacApps: Bool

    public init(acceptsInputMidTurn: Bool, canInterrupt: Bool, canStopTasks: Bool, changesModelInPlace: Bool,
                changesEffortInPlace: Bool, permissionModes: [PermissionModeOption],
                modesWithoutAsking: Set<String> = [],
                supportsFastMode: Bool, attachmentKinds: Set<Attachment.Kind>, addsFoldersInPlace: Bool,
                reportsBackgroundTasks: Bool = true, reportsPlanUsage: Bool = true, assignsSessionIDs: Bool = false,
                savesCopiesAtOpen: Bool = false, opensAhead: Bool = false,
                canSendNow: Bool = false, hasSubSessions: Bool = false, canGoBack: Bool = false,
                interruptStopsSubagents: Bool = false, canBeGivenMacApps: Bool = false) {
        self.acceptsInputMidTurn = acceptsInputMidTurn
        self.canInterrupt = canInterrupt
        self.canStopTasks = canStopTasks
        self.changesModelInPlace = changesModelInPlace
        self.changesEffortInPlace = changesEffortInPlace
        self.permissionModes = permissionModes
        self.supportsFastMode = supportsFastMode
        self.attachmentKinds = attachmentKinds
        self.addsFoldersInPlace = addsFoldersInPlace
        self.reportsBackgroundTasks = reportsBackgroundTasks
        self.reportsPlanUsage = reportsPlanUsage
        self.assignsSessionIDs = assignsSessionIDs
        self.savesCopiesAtOpen = savesCopiesAtOpen
        self.opensAhead = opensAhead
        self.canSendNow = canSendNow
        self.hasSubSessions = hasSubSessions
        self.modesWithoutAsking = modesWithoutAsking
        self.canGoBack = canGoBack
        self.interruptStopsSubagents = interruptStopsSubagents
        self.canBeGivenMacApps = canBeGivenMacApps
    }
}

/// Another app that can continue the engine's sessions.
public struct CompanionApp: Sendable, Equatable {
    public let name: String
    private let sessionLinkPrefix: String

    /// `sessionLinkPrefix` followed by a session id is the link that opens it.
    public init(name: String, sessionLinkPrefix: String) {
        self.name = name
        self.sessionLinkPrefix = sessionLinkPrefix
    }

    public func link(to sessionID: String) -> URL? { URL(string: sessionLinkPrefix + sessionID) }
}

public struct EngineDescriptor: Sendable, Equatable {
    public let id: EngineID
    public let displayName: String
    public let cliName: String
    public let capabilities: EngineCapabilities
    /// Models and commands to offer before a live session reports its own.
    public let bundledCatalog: EngineCatalog
    /// Where the user sees the plan's full usage; nil when the engine has no such page.
    public let usagePageURL: URL?
    /// The delete confirmation's note for a session with saved history.
    public let deletedHistoryNote: String
    public let companionApp: CompanionApp?
    /// What a side chat knows and can do.
    public let sideChatNote: String
    public let logo: EngineLogo?
    /// nil for an agent Shuttle can't help to set up.
    public let setup: AgentSetup?

    public init(id: EngineID, displayName: String, cliName: String, capabilities: EngineCapabilities,
                bundledCatalog: EngineCatalog, usagePageURL: URL? = nil,
                deletedHistoryNote: String = "Its history moves to the Trash.", companionApp: CompanionApp? = nil,
                sideChatNote: String = "", logo: EngineLogo? = nil, setup: AgentSetup? = nil) {
        self.id = id
        self.displayName = displayName
        self.cliName = cliName
        self.capabilities = capabilities
        self.bundledCatalog = bundledCatalog
        self.usagePageURL = usagePageURL
        self.deletedHistoryNote = deletedHistoryNote
        self.companionApp = companionApp
        self.sideChatNote = sideChatNote
        self.logo = logo
        self.setup = setup
    }
}

public enum EngineAvailability: Sendable, Equatable {
    case installed(executable: URL)
    case missing(cliName: String)
}

public struct SessionRequest: Sendable, Equatable {
    public var folder: URL
    public var resumeSessionID: String?
    /// The id a new session takes; ignored when resuming.
    public var newSessionID: String?
    /// A new session starts as a copy of this one; ignored when resuming.
    public var copiedSessionID: String?
    /// The copy holds only what came before this message of the user's.
    public var copyEndsBefore: UUID?
    public var model: String?
    public var effort: String?
    public var permissionMode: String?
    /// The mode beneath `permissionMode`, or beneath the shown one, for a mode that only adds to the one before it.
    public var previousPermissionMode: String?
    /// What the user saw while `permissionMode` is nil: the session must not open looser. Set only while opening.
    public var shownPermissionMode: String?
    /// nil leaves fast mode as the engine has it.
    public var fastMode: Bool?
    public var extraFolders: [URL]
    /// Removed since the last open that carried this list, for engines whose sessions remember their folders.
    public var droppedFolders: [URL]
    /// `folder` is then only where the process runs.
    public var hasNoFolder: Bool
    /// Where the agent runs while `folder`, a worktree, is gone. Set only while opening.
    public var standInFolder: URL?
    /// nil gives the session nothing to do with others. Set only while opening.
    public var familyRole: FamilyRole?
    /// What other sessions call it; nil leaves that to the agent. Set only while opening.
    public var name: String?
    /// nil when nothing was ever chosen for the session.
    public var toolServers: ToolServerChoices?
    /// The servers known to be off. Set only while opening.
    public var offToolServers: Set<String>
    /// The user turned on `AgentEngine.appControlState` for this session.
    public var usesMacApps: Bool

    public init(folder: URL, resumeSessionID: String? = nil, newSessionID: String? = nil, model: String? = nil,
                effort: String? = nil, permissionMode: String? = nil, previousPermissionMode: String? = nil,
                fastMode: Bool? = nil, extraFolders: [URL] = [], droppedFolders: [URL] = [],
                shownPermissionMode: String? = nil, hasNoFolder: Bool = false,
                copiedSessionID: String? = nil, copyEndsBefore: UUID? = nil, familyRole: FamilyRole? = nil,
                name: String? = nil, toolServers: ToolServerChoices? = nil, offToolServers: Set<String> = [],
                usesMacApps: Bool = false) {
        self.folder = folder
        self.resumeSessionID = resumeSessionID
        self.newSessionID = newSessionID
        self.copiedSessionID = copiedSessionID
        self.copyEndsBefore = copyEndsBefore
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
        self.previousPermissionMode = previousPermissionMode
        self.shownPermissionMode = shownPermissionMode
        self.fastMode = fastMode
        self.extraFolders = extraFolders
        self.droppedFolders = droppedFolders
        self.hasNoFolder = hasNoFolder
        self.familyRole = familyRole
        self.name = name
        self.toolServers = toolServers
        self.offToolServers = offToolServers
        self.usesMacApps = usesMacApps
    }

    public var runFolder: URL { standInFolder ?? folder }
}

/// A nil field is one the engine can't say.
public struct ResumeSettings: Sendable, Equatable {
    public var model: String?
    public var effort: String?
    public var permissionMode: String?
    /// The mode beneath `permissionMode`, when that only adds to another.
    public var previousPermissionMode: String?

    public init(model: String? = nil, effort: String? = nil, permissionMode: String? = nil,
                previousPermissionMode: String? = nil) {
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
        self.previousPermissionMode = previousPermissionMode
    }
}

public struct UserInput: Sendable, Equatable {
    public var id: UUID
    public var text: String
    public var attachments: [Attachment]
    /// False for what Shuttle sends for another session: the turn it begins is the agent's.
    public var isFromUser: Bool
    /// `send` returns only once the agent's process has it, not when it is held for later.
    public var waitsUntilWritten = false

    public init(id: UUID = UUID(), text: String, attachments: [Attachment] = [], isFromUser: Bool = true) {
        self.id = id
        self.text = text
        self.attachments = attachments
        self.isFromUser = isFromUser
    }
}

public enum SessionControl: Sendable, Equatable {
    case interrupt
    case sendNow
    case setModel(String)
    case setEffort(String)
    case setPermissionMode(String)
    case stopTask(id: String)
    case setFastMode(Bool)
    case setExtraFolders([URL])
    /// What other sessions call it.
    case setName(String)
}

public protocol AgentEngine: Sendable {
    var descriptor: EngineDescriptor { get }
    func availability() async -> EngineAvailability
    func open(_ request: SessionRequest) async throws -> any LiveSession
    /// Newest first in each folder; every summary's `folder` is one of `folders`, as passed.
    func sessions(in folders: [URL]) async throws -> [SessionSummary]
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry]
    /// Removes the session the way `descriptor.deletedHistoryNote` tells the user.
    func deleteSession(_ sessionID: String, in folder: URL) async throws
    /// Folders whose changes mean the session list of `folder` may change.
    func historyDirectories(for folder: URL) -> [URL]
    /// Whether a change at `path`, a canonical one below those directories, can change what `sessions(in:)` answers.
    func canChangeSessions(_ path: String) -> Bool
    /// A task's transcript as thread entries; engines that keep none throw.
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry]
    /// The engine's models and `folder`'s commands, without a session.
    func catalog(in folder: URL) async throws -> EngineCatalog
    /// One sentence the user should know about the installed CLI.
    func advisory() async -> String?
    /// The CLI in use and its version; nil when it isn't installed.
    func installation() async -> EngineInstallation?
    /// Whether the agent can work now. Never waits for the login shell.
    func state() async -> AgentState
    /// Opens the browser itself and ends once the user has signed in; nil when it isn't installed.
    func signInCommand() async -> CLICommand?
    /// Whether the user has a copy that Shuttle doesn't use.
    func hasCopyElsewhere() async -> Bool
    /// What a session with saved history opens with where the request names nothing; nil when the engine can't say.
    /// `folder` is where the session would open.
    func resumeSettings(of sessionID: String, in folder: URL) async -> ResumeSettings?
    /// Like the mode in `resumeSettings`, for an engine that must ask its agent first; shown, and never copied.
    /// `runFolder` is where the session would open, which isn't `folder` when that is gone.
    func modeInEffect(of sessionID: String, in folder: URL, runFolder: URL) async -> String?
    /// How full a saved session's context is, without opening it; nil when the engine can't say.
    /// `model` is the one it would open with, nil for its own; `runFolder` as in `modeInEffect`.
    func savedContextUsage(of sessionID: String, in folder: URL, runFolder: URL, model: String?) async -> ContextUsage?
    /// How to show a mode id the catalog may not list; nil for an id the engine doesn't know.
    func modeOption(for id: String) -> PermissionModeOption?
    /// What a new session in the home folder would use, with `model` when given; nil when the agent can't be asked.
    func defaultsInEffect(model: String?) async -> SessionDefaults?
    /// The installed CLI is another version: whatever still runs the old one starts anew for its next call.
    func cliChanged() async
    /// Read on its own, so a listing never waits for it.
    func companionRecords() async -> CompanionRecords
    /// Whether a process has the session open, Shuttle's own or another app's; nil when the engine can't tell.
    func hasProcess(for sessionID: String) async -> Bool?
    /// True while `folder` has settings of its own for the agent and nobody has said whether to use them.
    func asksToTrust(_ folder: URL) async -> Bool
    /// The user's answer, which the engine keeps; until a yes, the folder's own settings stay unused.
    func setTrust(_ trusted: Bool, for folder: URL) async
    /// Every server a session in `folder` could have, the ones that are off included.
    func toolServers(in folder: URL) async throws -> ToolServerList
    /// Like `LiveSession.signIn`, without a session.
    func signIn(to server: String, in folder: URL, open: @escaping OpenSignInPage) async throws
    /// Changes the agent's own settings, so also what other apps that use it get.
    /// `exceptInTerminal`: a line in `terminalStartupFile()` keeps them out there.
    func turnOnAccountServers(exceptInTerminal: Bool) async throws
    /// nil when Shuttle can't keep the account's servers out of Terminal.
    func terminalStartupFile() -> URL?
    /// Whether a session can be given the apps on this Mac; nil when that is no choice, as the agent can or can't by itself.
    func appControlState() async -> AppControlState?
}

extension AgentEngine {
    public func sessions(in folder: URL) async throws -> [SessionSummary] { try await sessions(in: [folder]) }
    public func advisory() async -> String? { nil }
    public func installation() async -> EngineInstallation? { nil }
    public func state() async -> AgentState { .unknown }
    public func signInCommand() async -> CLICommand? { nil }
    public func hasCopyElsewhere() async -> Bool { false }
    public func resumeSettings(of sessionID: String, in folder: URL) async -> ResumeSettings? { nil }
    public func modeInEffect(of sessionID: String, in folder: URL, runFolder: URL) async -> String? { nil }
    public func savedContextUsage(of sessionID: String, in folder: URL, runFolder: URL,
                                  model: String?) async -> ContextUsage? { nil }
    public func modeOption(for id: String) -> PermissionModeOption? { nil }
    public func defaultsInEffect(model: String?) async -> SessionDefaults? { nil }
    public func cliChanged() async {}
    public func companionRecords() async -> CompanionRecords { CompanionRecords() }
    public func canChangeSessions(_ path: String) -> Bool { true }
    public func hasProcess(for sessionID: String) async -> Bool? { nil }
    public func asksToTrust(_ folder: URL) async -> Bool { false }
    public func setTrust(_ trusted: Bool, for folder: URL) async {}
    public func toolServers(in folder: URL) async throws -> ToolServerList { throw ToolServersUnknown() }
    public func signIn(to server: String, in folder: URL, open: @escaping OpenSignInPage) async throws {
        throw SignInFailed(nil)
    }
    public func turnOnAccountServers(exceptInTerminal: Bool) async throws { throw ToolServersUnknown() }
    public func terminalStartupFile() -> URL? { nil }
    public func appControlState() async -> AppControlState? { nil }
}

/// Thrown by `LiveSession.perform`: the engine can apply this only in a new process.
public struct RequiresReopen: Error, Equatable {
    public init() {}
}

/// How far a conversation went back.
public struct WentBack: Sendable, Equatable {
    /// The conversation now ends before this message; nil when nothing was removed.
    public let reached: UUID?
    /// Why it didn't get to the message asked for.
    public let problem: String?

    public init(reached: UUID?, problem: String? = nil) {
        self.reached = reached
        self.problem = problem
    }
}

/// `events` ends with `.ended(exitCode:)` and then finishes.
public protocol LiveSession: AnyObject, Sendable {
    var events: AsyncStream<EngineEvent> { get }
    func send(_ input: UserInput) async throws
    func perform(_ control: SessionControl) async throws
    func respond(to requestID: String, with decision: ApprovalDecision) async throws
    /// Removes the message and all that follows, but restores no files. `later`: the messages after it, newest first.
    func goBack(before messageID: UUID, past later: [UUID]) async throws -> WentBack
    /// Names the session after `message` where the agent keeps its names; nil when it gave none.
    func makeTitle(for message: String) async throws -> String?
    /// Answers from the conversation as it is now and leaves it as it was; cancelling gives the answer up.
    func askSideQuestion(_ question: String, after earlier: [SideExchange]) async throws -> String
    /// Answers a `FamilyRequest`; one that was withdrawn is ignored.
    func answer(_ requestID: String, with answer: FamilyAnswer) async throws
    /// The servers this process has, as they are now; nil when the engine can't say.
    func toolServers() async throws -> [ToolServer]?
    /// Returns once the user has signed in and the process has the server's tools; cancelling gives up.
    func signIn(to server: String, open: @escaping OpenSignInPage) async throws
    /// The user signed in to it in another process.
    func reconnect(_ server: String) async
    // See docs/notes/implementation-notes.md#livesession-close-contract
    func close() async
    // See docs/notes/implementation-notes.md#process-group-on-quit
    func terminateNow()
}

extension LiveSession {
    public func makeTitle(for message: String) async throws -> String? { nil }
    public func goBack(before messageID: UUID, past later: [UUID]) async throws -> WentBack {
        WentBack(reached: nil, problem: "This agent can't go back to an earlier message.")
    }
    public func answer(_ requestID: String, with answer: FamilyAnswer) async throws {}
    public func toolServers() async throws -> [ToolServer]? { nil }
    public func signIn(to server: String, open: @escaping OpenSignInPage) async throws { throw SignInFailed(nil) }
    public func reconnect(_ server: String) async {}
    /// The server's state once it neither connects nor waits for a sign-in, or as it is at `limit`.
    package func settledState(of server: String, within limit: Duration) async throws -> ToolServer.State? {
        let deadline = ContinuousClock.now + limit
        while true {
            let state = try await toolServers()?.first { $0.id == server }?.state
            guard state == .connecting || state == .needsSignIn, ContinuousClock.now < deadline else { return state }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    public func askSideQuestion(_ question: String, after earlier: [SideExchange]) async throws -> String {
        throw SideQuestionRefused("This agent can't answer side questions.")
    }
}
