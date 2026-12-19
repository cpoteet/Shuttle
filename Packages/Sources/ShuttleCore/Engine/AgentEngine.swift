import Foundation

public struct EngineID: Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public static let claude = EngineID(rawValue: "claude")
    public static let codex = EngineID(rawValue: "codex")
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
    public let permissionModes: [PermissionModeOption]

    public init(acceptsInputMidTurn: Bool, canInterrupt: Bool, canStopTasks: Bool, changesModelInPlace: Bool,
                changesEffortInPlace: Bool, permissionModes: [PermissionModeOption]) {
        self.acceptsInputMidTurn = acceptsInputMidTurn
        self.canInterrupt = canInterrupt
        self.canStopTasks = canStopTasks
        self.changesModelInPlace = changesModelInPlace
        self.changesEffortInPlace = changesEffortInPlace
        self.permissionModes = permissionModes
    }
}

public struct EngineDescriptor: Sendable, Equatable {
    public let id: EngineID
    public let displayName: String
    public let cliName: String
    public let capabilities: EngineCapabilities

    public init(id: EngineID, displayName: String, cliName: String, capabilities: EngineCapabilities) {
        self.id = id
        self.displayName = displayName
        self.cliName = cliName
        self.capabilities = capabilities
    }
}

public enum EngineAvailability: Sendable, Equatable {
    case installed(executable: URL)
    case missing(cliName: String)
}

public struct SessionRequest: Sendable, Equatable {
    public var folder: URL
    public var resumeSessionID: String?
    public var model: String?
    public var effort: String?
    public var permissionMode: String?

    public init(folder: URL, resumeSessionID: String? = nil, model: String? = nil,
                effort: String? = nil, permissionMode: String? = nil) {
        self.folder = folder
        self.resumeSessionID = resumeSessionID
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
    }
}

public struct UserInput: Sendable, Equatable {
    public var id: UUID
    public var text: String

    public init(id: UUID = UUID(), text: String) {
        self.id = id
        self.text = text
    }
}

public enum SessionControl: Sendable, Equatable {
    case interrupt
    case setModel(String)
    case setEffort(String)
    case setPermissionMode(String)
    case stopTask(id: String)
}

public protocol AgentEngine: Sendable {
    var descriptor: EngineDescriptor { get }
    func availability() async -> EngineAvailability
    func open(_ request: SessionRequest) async throws -> any LiveSession
}

/// `events` ends with `.ended(exitCode:)` and then finishes.
public protocol LiveSession: AnyObject, Sendable {
    var events: AsyncStream<EngineEvent> { get }
    func send(_ input: UserInput) async throws
    func perform(_ control: SessionControl) async throws
    func respond(to requestID: String, with decision: ApprovalDecision) async throws
    // See docs/notes/implementation-notes.md#livesession-close-contract
    func close() async
    // See docs/notes/implementation-notes.md#process-group-on-quit
    func terminateNow()
}
