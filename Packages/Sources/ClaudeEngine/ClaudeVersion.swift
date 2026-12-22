import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#cli-version-warning
enum ClaudeVersion {
    static let productName = "Claude Code"
    private static let oldestSupported = CLIVersion(2, 1, 345)

    /// nil when the version is recent enough or unknown.
    static func advisory(for version: CLIVersion?, updateCommand: String?) -> String? {
        guard let version, version < oldestSupported else { return nil }
        let advice = updateCommand.map { "Run “\($0)”." } ?? "Update \(productName)."
        return "\(productName) \(version) is older than \(oldestSupported). Auto mode stops working in older "
            + "versions on February 16, 2027. " + advice
    }
}
