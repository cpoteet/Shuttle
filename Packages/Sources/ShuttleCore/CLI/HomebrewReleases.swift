import Foundation

// See docs/notes/implementation-notes.md#update-notice
public struct HomebrewReleases: Sendable {
    public enum Answer: Sendable, Equatable { case version(CLIVersion), unreadable, unreachable }

    private struct Cask: Decodable {
        let version: String
    }

    private struct Formula: Decodable {
        struct Versions: Decodable { let stable: String }
        let versions: Versions
    }

    private static let site = URL(string: "https://formulae.brew.sh/api")!
    private static let timeLimit: TimeInterval = 10

    private let fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// `fetch` replaces the network, for tests.
    public init(fetch: (@Sendable (URLRequest) async throws -> (Data, URLResponse))? = nil) {
        self.fetch = fetch ?? Self.privateFetch()
    }

    static func request(for install: HomebrewInstall) -> URLRequest {
        let page = site.appending(path: install.isCask ? "cask" : "formula").appending(path: "\(install.name).json")
        var request = URLRequest(url: page)
        request.setValue("Shuttle", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.httpShouldHandleCookies = false
        return request
    }

    public func latest(of install: HomebrewInstall) async -> Answer {
        guard let (data, response) = try? await fetch(Self.request(for: install)), !Self.isOutage(response) else {
            return .unreachable
        }
        let decoder = JSONDecoder()
        let text = install.isCask
            ? try? decoder.decode(Cask.self, from: data).version
            : try? decoder.decode(Formula.self, from: data).versions.stable
        return text.flatMap { CLIVersion($0) }.map(Answer.version) ?? .unreadable
    }

    private static func isOutage(_ response: URLResponse) -> Bool {
        guard let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return status == 429 || (500..<600).contains(status)
    }

    private static func privateFetch() -> @Sendable (URLRequest) async throws -> (Data, URLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeLimit
        configuration.timeoutIntervalForResource = timeLimit
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        return { try await session.data(for: $0) }
    }
}
