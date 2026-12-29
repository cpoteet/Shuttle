import Foundation

/// An MCP server as the user sees it.
public struct ToolServer: Sendable, Equatable, Identifiable {
    public enum Source: String, Sendable, Codable { case user, plugin, project, agent, account }

    public enum State: Sendable, Equatable {
        case ready, connecting, needsSignIn
        case failed(String?)
        /// The agent's own settings keep it off.
        case offInAgent
    }

    /// The agent's own name for it.
    public let id: String
    public let name: String
    public let source: Source
    public var toolCount: Int?
    /// What it adds to a new session.
    public var estimatedTokens: Int?
    /// Without a choice of the user's.
    public let startsOn: Bool
    /// On in a session that has nothing stored about servers.
    public let staysOnUnchosen: Bool
    public var canSwitch: Bool
    public var state: State
    public var icon: ToolServerIcon?

    public init(id: String, name: String, source: Source, toolCount: Int? = nil,
                estimatedTokens: Int? = nil, startsOn: Bool, staysOnUnchosen: Bool = false, canSwitch: Bool = true,
                state: State = .ready, icon: ToolServerIcon? = nil) {
        self.id = id
        self.name = name
        self.source = source
        self.toolCount = toolCount
        self.estimatedTokens = estimatedTokens
        self.startsOn = startsOn
        self.staysOnUnchosen = staysOnUnchosen
        self.canSwitch = canSwitch
        self.state = state
        self.icon = icon
    }

    public func isOn(in choices: ToolServerChoices?) -> Bool {
        let choices = choices ?? .unchosen
        return choices[id] ?? isOnByRule(choices)
    }

    fileprivate func isOnByRule(_ choices: ToolServerChoices) -> Bool {
        startsOn || staysOnUnchosen && choices.startedUnchosen
    }

    private static let errorLimit = 200

    /// An address, a host with its port, a value with its name, or something as long as a key.
    private static func isTelling(_ word: Substring) -> Bool {
        word.contains("://") || word.contains(/[\w.\-]+:\d{2,5}\b/) || word.contains(/\w=./)
            || word.contains(/[A-Za-z0-9_\-]{24,}/) && word.contains(where: \.isNumber)
    }

    /// The first line of an error without what could tell where a server is or hold a key.
    package static func safeLine(_ error: String) -> String? {
        let line = error.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline).first ?? ""
        let words = line.split(separator: " ").map { isTelling($0) ? "…" : String($0) }
        let text = String(words.joined(separator: " ").prefix(errorLimit))
        return text.isEmpty ? nil : text
    }
}

/// Where the user departs from the servers' own rules. See docs/notes/implementation-notes.md#tool-servers
public struct ToolServerChoices: Sendable, Equatable, Codable {
    /// Of a session that had nothing stored when its first choice was made.
    package static let unchosen = ToolServerChoices(startedUnchosen: true)

    private var choices: [String: Bool] = [:]
    /// What such a session had without being asked stays on; new sessions don't have it.
    public let startedUnchosen: Bool

    public init() { self.init(startedUnchosen: false) }

    private init(startedUnchosen: Bool) { self.startedUnchosen = startedUnchosen }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        choices = try container.decode([String: Bool].self, forKey: .choices)
        startedUnchosen = try container.decodeIfPresent(Bool.self, forKey: .startedUnchosen) ?? false
    }

    public subscript(id: String) -> Bool? { choices[id] }

    public var turnedOn: Set<String> { Set(choices.filter(\.value).keys) }
    public var turnedOff: Set<String> { Set(choices.filter { !$0.value }.keys) }

    /// A choice equal to the rule is forgotten.
    public mutating func set(_ server: ToolServer, on: Bool) {
        choices[server.id] = on == server.isOnByRule(self) ? nil : on
    }
}

public struct ToolServerList: Sendable, Equatable {
    public var servers: [ToolServer]
    /// The agent's own settings leave out all servers of the user's account.
    public var accountServersAreOff: Bool

    public init(servers: [ToolServer], accountServersAreOff: Bool = false) {
        self.servers = servers
        self.accountServersAreOff = accountServersAreOff
    }
}

/// Shows the user a page to sign in on.
public typealias OpenSignInPage = @Sendable (URL) async throws -> Void

public struct SignInFailed: LocalizedError, Equatable {
    public let reason: String?

    public init(_ reason: String?) { self.reason = reason }

    public var errorDescription: String? { reason }

    package static let timedOut = SignInFailed("The browser gave no answer in time.")
    package static let limit: Duration = .seconds(300)
}

/// The engine can't list its servers.
public struct ToolServersUnknown: Error, Equatable {
    public init() {}
}
