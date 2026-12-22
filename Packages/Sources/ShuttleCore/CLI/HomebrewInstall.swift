import Foundation

// See docs/notes/implementation-notes.md#finding-the-cli
public struct HomebrewInstall: Sendable, Equatable {
    public static let defaultPrefixes = ["/opt/homebrew", "/usr/local"]

    public let name: String
    public let isCask: Bool

    public var upgradeCommand: String { isCask ? "brew upgrade --cask \(name)" : "brew upgrade \(name)" }

    /// nil unless `executable`, with its links followed, is inside a prefix's Caskroom or Cellar.
    public init?(executable: URL, prefixes: [String] = defaultPrefixes) {
        let target = executable.resolvingSymlinksInPath().path
        for prefix in prefixes {
            let root = URL(fileURLWithPath: prefix).resolvingSymlinksInPath().path
            for (folder, isCask) in [("Caskroom", true), ("Cellar", false)] {
                let base = "\(root)/\(folder)/"
                guard target.hasPrefix(base) else { continue }
                let parts = target.dropFirst(base.count).split(separator: "/")
                guard parts.count >= 2 else { continue }
                name = String(parts[0])
                self.isCask = isCask
                return
            }
        }
        return nil
    }
}
