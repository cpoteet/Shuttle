import Foundation

// See docs/notes/implementation-notes.md#outputs
nonisolated enum PageTitle {
    /// Their paths hold names, like a repository's, and not titles.
    private static let codeHosts = ["github.com", "gitlab.com", "bitbucket.org", "localhost"]
    private static let capitals: Set<String> = [
        "ai", "api", "cli", "css", "faq", "html", "http", "json", "mcp", "pdf", "sdk", "sql", "ui", "url", "ux", "xml",
    ]

    /// The words in the last part of an address: `/17154008-monthly-api-credits`.
    static func inAddress(_ url: URL) -> String? {
        guard !isOnCodeHost(url),
              let name = url.pathComponents.last(where: { $0 != "/" && !$0.allSatisfy(\.isNumber) }) else { return nil }
        var words = name.replacing(/\.(html?|php|aspx?|md)$/, with: "").split { "-_".contains($0) }
        while let first = words.first, isID(first) { words.removeFirst() }
        while let last = words.last, isID(last) { words.removeLast() }
        guard !words.contains(where: isID), words.count(where: { $0.count > 1 && $0.allSatisfy(\.isLetter) }) >= 3
        else { return nil }
        let title = words.map { capitals.contains($0.lowercased()) ? $0.uppercased() : String($0) }
            .joined(separator: " ")
        return title.prefix(1).uppercased() + title.dropFirst()
    }

    static func endsInRandomID(_ url: URL) -> Bool {
        guard !isOnCodeHost(url), let name = url.pathComponents.last(where: { $0 != "/" }) else { return false }
        if UUID(uuidString: name) != nil { return true }
        guard let last = name.split(whereSeparator: { "-_".contains($0) }).last,
              last.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        let numbers = last.split { !$0.isNumber }
        if numbers.first?.count == last.count { return last.count >= 10 }
        return last.count >= 8 && numbers.count >= 2 || last.count >= 16 && !numbers.isEmpty
    }

    /// nil for one that is empty or only the address again.
    static func cleaned(_ title: String, of url: URL) -> String? {
        let title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty || title == url.absoluteString || title == OutputsCollector.name(of: url) ? nil : title
    }

    private static func isOnCodeHost(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        return codeHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Eight or more letters and digits mixed, or a number longer than a year.
    private static func isID(_ word: Substring) -> Bool {
        guard word.contains(where: \.isNumber) else { return false }
        return word.count >= (word.contains(where: \.isLetter) ? 8 : 5)
    }
}
