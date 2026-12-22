import Foundation

// See docs/notes/implementation-notes.md#cli-in-use
public struct EngineInstallation: Sendable, Equatable {
    public let productName: String
    public let executable: URL
    public let version: CLIVersion?
    /// nil for a copy Homebrew didn't install.
    public let homebrew: HomebrewInstall?
    public let testedVersion: CLIVersion?

    public init(productName: String, executable: URL, versionOutput: String?, versionPrefix: String = "",
                testedVersion: String?, homebrewPrefixes: [String] = HomebrewInstall.defaultPrefixes) {
        self.productName = productName
        self.executable = executable
        version = versionOutput.flatMap { CLIVersion($0, after: versionPrefix) }
        homebrew = HomebrewInstall(executable: executable, prefixes: homebrewPrefixes)
        self.testedVersion = testedVersion.flatMap { CLIVersion($0) }
    }

    /// Who installed the CLI; nil when Shuttle can't tell.
    public var source: String? { homebrew == nil ? nil : "Homebrew" }
    public var updateCommand: String? { homebrew?.upgradeCommand }

    public var path: String { (executable.path as NSString).abbreviatingWithTildeInPath }

    public var summary: String {
        let name = version.map { "\(productName) \($0)" } ?? productName
        return [name, source ?? path, status].joined(separator: " · ")
    }

    private var status: String {
        guard let version else { return "Version not readable" }
        guard let testedVersion else { return "Not tested yet" }
        if version == testedVersion { return "Tested" }
        return "\(version > testedVersion ? "Newer" : "Older") than the last tested version (\(testedVersion))"
    }
}
