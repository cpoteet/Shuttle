// See docs/notes/implementation-notes.md#update-notice
public struct CLIUpdate: Sendable, Equatable, Identifiable {
    public let id: EngineID
    public let text: String
    public let command: String

    public init(id: EngineID, text: String, command: String) {
        self.id = id
        self.text = text
        self.command = command
    }

    /// nil unless Homebrew installed the CLI and has a newer version than the one in use.
    init?(id: EngineID, installation: EngineInstallation, latestVersions: [String: String]) {
        guard let homebrew = installation.homebrew, let version = installation.version,
              let latest = latestVersions[homebrew.name].flatMap({ CLIVersion($0) }), latest > version
        else { return nil }
        self.init(id: id, text: "\(installation.productName) \(latest) is available",
                  command: homebrew.upgradeCommand)
    }
}
