import Foundation
import ShuttleCore
import Synchronization

// See docs/notes/implementation-notes.md#folders-nobody-trusted-yet
final class ClaudeFolderTrust: Sendable {
    static let ownSettingsOnly = ["--setting-sources", "user"]

    /// Where Claude Code's own trust dialog keeps its answers.
    private let stateFile: URL
    /// The user's own settings folder, which is nobody's project setup.
    private let userFolder: String
    /// nil keeps the answers only while the engine lives.
    private let answersFile: URL?
    private let answers: Mutex<[String: Bool]>

    init(stateFile: URL, userSettings: URL, answersFile: URL?) {
        self.stateFile = stateFile
        userFolder = HistoryWatcher.canonicalPath(userSettings.deletingLastPathComponent())
        self.answersFile = answersFile
        let saved = answersFile.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: Bool].self, from: $0) }
        answers = Mutex(saved ?? [:])
    }

    func isTrusted(_ folder: URL) -> Bool {
        let chain = Self.chain(above: folder)
        let own = answers.withLock { $0 }
        if chain.contains(where: { own[$0] == true }) { return true }
        guard let data = try? Data(contentsOf: stateFile, options: .mappedIfSafe),
              let projects = (try? JSONDecoder().decode(JSONValue.self, from: data))?["projects"] else { return false }
        return chain.contains { projects[$0]?["hasTrustDialogAccepted"]?.boolValue == true }
    }

    /// True while the folder has a setup of its own and nobody has said whether to use it.
    func asks(about folder: URL) -> Bool {
        let key = HistoryWatcher.canonicalPath(folder)
        guard answers.withLock({ $0[key] }) == nil, hasOwnSetup(folder) else { return false }
        return !isTrusted(folder)
    }

    func answer(_ trusted: Bool, for folder: URL) {
        let saved = answers.withLock { answers in
            answers[HistoryWatcher.canonicalPath(folder)] = trusted
            return answers
        }
        guard let answersFile, let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: answersFile, options: .atomic)
    }

    /// Settings, hooks, commands and skills are in `.claude`, the folder's servers in `.mcp.json`.
    private func hasOwnSetup(_ folder: URL) -> Bool {
        let own = folder.appending(path: ".claude")
        if FileManager.default.fileExists(atPath: folder.appending(path: ".mcp.json").path) { return true }
        return FileManager.default.fileExists(atPath: own.path) && HistoryWatcher.canonicalPath(own) != userFolder
    }

    /// The folder and every folder above it, as Claude Code writes them.
    private static func chain(above folder: URL) -> [String] {
        var paths: [String] = []
        var path = HistoryWatcher.canonicalPath(folder)
        while true {
            paths.append(path)
            let parent = (path as NSString).deletingLastPathComponent
            if parent == path || parent.isEmpty { return paths }
            path = parent
        }
    }
}
