import Foundation

// See docs/notes/implementation-notes.md#shuttle-and-shuttle-dev
public struct AppIdentity: Equatable, Sendable {
    public static let current = AppIdentity(bundleIdentifier: Bundle.main.bundleIdentifier)

    /// Also the name of its folder in Application Support.
    public let name: String

    var isReleased: Bool { name == "Shuttle" }

    public init(bundleIdentifier: String?) {
        name = bundleIdentifier == "com.siolon.Shuttle" ? "Shuttle" : "Shuttle Dev"
    }
}
