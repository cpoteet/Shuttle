import Foundation

// See docs/notes/implementation-notes.md#shuttles-own-updates
public struct ShuttleRelease: Sendable, Equatable {
    public static let download = URL(string: "https://github.com/cpoteet/Shuttle/releases/latest/download/Shuttle.zip")!

    public let installed: CLIVersion
    public let latest: CLIVersion

    public init(installed: CLIVersion, latest: CLIVersion) {
        self.installed = installed
        self.latest = latest
    }

    /// The version is in the fragment, which a browser never sends.
    public var whatsNew: URL { URL(string: "https://shuttle.siolon.com/whats-new.html#from=\(installed)")! }
}

public struct ShuttleReleases: Sendable {
    private static let page = URL(string: "https://api.github.com/repos/cpoteet/Shuttle/releases/latest")!

    private struct Release: Decodable {
        let tag: String

        enum CodingKeys: String, CodingKey { case tag = "tag_name" }
    }

    let installed: CLIVersion
    private let fetch: HomebrewReleases.Fetch

    /// nil for any build but a released one. `fetch` replaces the network, for tests.
    public init?(app: AppIdentity = .current, version: String?, fetch: HomebrewReleases.Fetch? = nil) {
        guard app.isReleased, let installed = version.flatMap({ CLIVersion($0) }) else { return nil }
        self.installed = installed
        self.fetch = fetch ?? HomebrewReleases.privateFetch()
    }

    func latest() async -> HomebrewReleases.Answer {
        var request = HomebrewReleases.request(for: Self.page)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await fetch(request) else { return .unreachable }
        // GitHub's "too many requests": asking again soon would prolong it.
        if let status = (response as? HTTPURLResponse)?.statusCode, status == 403 || status == 429 { return .unreadable }
        guard !HomebrewReleases.isOutage(response) else { return .unreachable }
        let release = try? JSONDecoder().decode(Release.self, from: data)
        return release.flatMap { CLIVersion($0.tag) }.map(HomebrewReleases.Answer.version) ?? .unreadable
    }
}
