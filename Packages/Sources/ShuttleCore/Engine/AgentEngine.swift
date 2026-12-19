import Foundation

public struct EngineID: Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public static let claude = EngineID(rawValue: "claude")
    public static let codex = EngineID(rawValue: "codex")
}

public struct EngineDescriptor: Sendable, Equatable {
    public let id: EngineID
    public let displayName: String
    public let cliName: String

    public init(id: EngineID, displayName: String, cliName: String) {
        self.id = id
        self.displayName = displayName
        self.cliName = cliName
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
    public var text: String

    public init(text: String) { self.text = text }
}

public protocol AgentEngine: Sendable {
    var descriptor: EngineDescriptor { get }
    func availability() async -> EngineAvailability
    func open(_ request: SessionRequest) async throws -> any LiveSession
}

/// One running agent session. `events` ends with `.ended(exitCode:)` and then finishes.
public protocol LiveSession: AnyObject, Sendable {
    var events: AsyncStream<EngineEvent> { get }
    func send(_ input: UserInput) async throws
    /// Shuts the session down. Before returning it must have yielded the session's
    /// final events (outcomes of tasks that finished meanwhile, then `.ended`) and
    /// finished `events`. The caller reads the remaining buffered events after this
    /// returns, for a bounded time. Also called when the session already ended on its
    /// own; then it returns once `events` has finished.
    func close() async
    /// The last-resort stop for when the app quits and cannot wait for `close()`: asks the
    /// session's process, and the commands it started, to stop now. Synchronous and safe
    /// from any thread; best effort, it does not wait for the exit. Does nothing once the
    /// process has exited. The session still ends through `events` as usual.
    func terminateNow()
}
