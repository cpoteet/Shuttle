/// One agent's values for new sessions: the user's choices in Settings, nil when unset, or what the agent says it uses.
public struct SessionDefaults: Codable, Equatable, Sendable {
    public var model: String?
    public var effort: String?
    public var permissionMode: String?
    public var fastMode: Bool?

    public init(model: String? = nil, effort: String? = nil, permissionMode: String? = nil, fastMode: Bool? = nil) {
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
        self.fastMode = fastMode
    }

    // See docs/notes/implementation-notes.md#session-defaults
    public init(from decoder: any Decoder) {
        let container = try? decoder.container(keyedBy: CodingKeys.self)
        model = try? container?.decodeIfPresent(String.self, forKey: .model)
        effort = try? container?.decodeIfPresent(String.self, forKey: .effort)
        permissionMode = try? container?.decodeIfPresent(String.self, forKey: .permissionMode)
        fastMode = try? container?.decodeIfPresent(Bool.self, forKey: .fastMode)
    }
}
