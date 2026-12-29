import Foundation

// See docs/notes/implementation-notes.md#tool-servers
/// A site's own icon, asked of the site itself.
public enum SiteIcon {
    public typealias Get = @Sendable (URL) async -> (data: Data, url: URL)?

    private static let sizeLimit = 1_000_000
    /// The head of a page names its icons.
    private static let pageLimit = 300_000
    private static let timeLimit: TimeInterval = 8

    /// The first answer that `isImage` accepts.
    public static func fetch(_ icon: ToolServerIcon, isImage: @Sendable (Data) -> Bool, get: Get = get) async -> Data? {
        switch icon {
        case .app: return nil
        case .image(let url):
            guard let answer = await get(url), isImage(answer.data) else { return nil }
            return answer.data
        case .site(let host):
            guard let root = URL(string: "https://\(host)/") else { return nil }
            let page = await get(root)
            let base = page?.url ?? root
            let named = page.map { links(in: String(decoding: $0.data.prefix(pageLimit), as: UTF8.self), base: base) } ?? []
            let usual = ["/apple-touch-icon.png", "/favicon.ico"].compactMap { URL(string: $0, relativeTo: base)?.absoluteURL }
            for url in named.prefix(4) + usual {
                if let answer = await get(url), isImage(answer.data) { return answer.data }
            }
            return nil
        }
    }

    /// The icons a page names, the best first: made for a home screen, then the largest.
    static func links(in html: String, base: URL) -> [URL] {
        html.matches(of: /<link\b[^>]*>/.ignoresCase()).compactMap { match -> (rank: Int, url: URL)? in
            let tag = String(match.output)
            guard let kind = attribute("rel", in: tag)?.lowercased(), kind.contains("icon"), !kind.contains("mask"),
                  let href = attribute("href", in: tag)?.replacing("&amp;", with: "&"),
                  let url = URL(string: href, relativeTo: base)?.absoluteURL, url.scheme == "https" else { return nil }
            let size = attribute("sizes", in: tag).flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
            return ((kind.contains("apple") ? 10_000 : 0) + min(size, 9_999), url)
        }.enumerated().sorted { ($1.element.rank, $0.offset) < ($0.element.rank, $1.offset) }.map(\.element.url)
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let pattern = try? Regex(#"\b\#(name)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#).ignoresCase(),
              let match = tag.firstMatch(of: pattern) else { return nil }
        return (1...3).lazy.compactMap { match.output[$0].substring }.first.map(String.init)
    }

    /// Without cookies or a cache, over https only.
    public static let get: Get = { url in
        guard url.scheme == "https", let host = url.host(), ToolServerIcon.isPublic(host) else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeLimit
        configuration.timeoutIntervalForResource = timeLimit
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (bytes, response) = try? await session.bytes(for: HomebrewReleases.request(for: url)),
              let answer = response as? HTTPURLResponse,
              answer.statusCode == 200, let end = answer.url, end.scheme == "https",
              answer.expectedContentLength <= Int64(sizeLimit) else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > sizeLimit { return nil }
            }
        } catch {
            return nil
        }
        return (data, end)
    }
}
