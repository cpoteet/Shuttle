import Foundation

public struct EngineID: Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public static let claude = EngineID(rawValue: "claude")
    public static let codex = EngineID(rawValue: "codex")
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

    public init(id: String, name: String, summary: String) {
        self.id = id
        self.name = name
        self.summary = summary
    }
}

public struct EngineCapabilities: Sendable, Equatable {
    public let acceptsInputMidTurn: Bool
    public let canInterrupt: Bool
    public let canStopTasks: Bool
    public let changesModelInPlace: Bool
    public let changesEffortInPlace: Bool
    public let canUndoFiles: Bool
    public let permissionModes: [PermissionModeOption]
    public let supportsFastMode: Bool
    public let attachmentKinds: Set<Attachment.Kind>
    public let addsFoldersInPlace: Bool

    public init(acceptsInputMidTurn: Bool, canInterrupt: Bool, canStopTasks: Bool, changesModelInPlace: Bool,
                changesEffortInPlace: Bool, canUndoFiles: Bool, permissionModes: [PermissionModeOption],
                supportsFastMode: Bool, attachmentKinds: Set<Attachment.Kind>, addsFoldersInPlace: Bool) {
        self.acceptsInputMidTurn = acceptsInputMidTurn
        self.canInterrupt = canInterrupt
        self.canStopTasks = canStopTasks
        self.changesModelInPlace = changesModelInPlace
        self.changesEffortInPlace = changesEffortInPlace
        self.canUndoFiles = canUndoFiles
        self.permissionModes = permissionModes
        self.supportsFastMode = supportsFastMode
        self.attachmentKinds = attachmentKinds
        self.addsFoldersInPlace = addsFoldersInPlace
    }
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

    public init(id: EngineID, displayName: String, cliName: String, capabilities: EngineCapabilities,
                bundledCatalog: EngineCatalog, usagePageURL: URL? = nil) {
        self.id = id
        self.displayName = displayName
        self.cliName = cliName
        self.capabilities = capabilities
        self.bundledCatalog = bundledCatalog
        self.usagePageURL = usagePageURL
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
    public var model: String?
    public var effort: String?
    public var permissionMode: String?
    /// nil leaves fast mode as the engine has it.
    public var fastMode: Bool?
    public var extraFolders: [URL]

    public init(folder: URL, resumeSessionID: String? = nil, newSessionID: String? = nil, model: String? = nil,
                effort: String? = nil, permissionMode: String? = nil, fastMode: Bool? = nil,
                extraFolders: [URL] = []) {
        self.folder = folder
        self.resumeSessionID = resumeSessionID
        self.newSessionID = newSessionID
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
        self.fastMode = fastMode
        self.extraFolders = extraFolders
    }
}

public struct UserInput: Sendable, Equatable {
    public var id: UUID
    public var text: String
    public var attachments: [Attachment]

    public init(id: UUID = UUID(), text: String, attachments: [Attachment] = []) {
        self.id = id
        self.text = text
        self.attachments = attachments
    }
}

public enum SessionControl: Sendable, Equatable {
    case interrupt
    case setModel(String)
    case setEffort(String)
    case setPermissionMode(String)
    case stopTask(id: String)
    case setFastMode(Bool)
    case setExtraFolders([URL])
}

public protocol AgentEngine: Sendable {
    var descriptor: EngineDescriptor { get }
    func availability() async -> EngineAvailability
    func open(_ request: SessionRequest) async throws -> any LiveSession
    /// Newest first.
    func sessions(in folder: URL) async -> [SessionSummary]
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry]
    /// Moves the session's files to the Trash.
    func deleteSession(_ sessionID: String, in folder: URL) async throws
    /// Folders whose changes mean the session list of `folder` may change.
    func historyDirectories(for folder: URL) -> [URL]
    /// A task's transcript as thread entries; engines that keep none throw.
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry]
}

/// `events` ends with `.ended(exitCode:)` and then finishes.
public protocol LiveSession: AnyObject, Sendable {
    var events: AsyncStream<EngineEvent> { get }
    func send(_ input: UserInput) async throws
    func perform(_ control: SessionControl) async throws
    func respond(to requestID: String, with decision: ApprovalDecision) async throws
    /// Restores files to how they were before the message; `preview` only lists them.
    func undoFiles(before messageID: UUID, preview: Bool) async throws -> FileUndo
    // See docs/notes/implementation-notes.md#livesession-close-contract
    func close() async
    // See docs/notes/implementation-notes.md#process-group-on-quit
    func terminateNow()
}
