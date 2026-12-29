import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#tool-servers
/// The key in Claude Code's own settings that keeps every connector out, wherever Claude Code runs.
enum ClaudeConnectorSetting {
    static let key = "disableClaudeAiConnectors"

    struct NotThere: LocalizedError, Equatable {
        var errorDescription: String? {
            "Another settings file of Claude Code turns connectors off, so Shuttle can’t turn them on."
        }
    }

    static func canRemove(from file: URL) throws -> Bool {
        removing(from: try String(contentsOf: file, encoding: .utf8)) != nil
    }

    /// Takes the key out and leaves every other character of the file as it was.
    static func remove(from file: URL) throws {
        let file = file.resolvingSymlinksInPath()
        let text = try String(contentsOf: file, encoding: .utf8)
        guard let edited = removing(from: text) else { throw NotThere() }
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        try Data(edited.utf8).write(to: file, options: .atomic)
        if let permissions = attributes[.posixPermissions] {
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
        }
    }

    /// nil unless the result is the same settings without the key.
    static func removing(from text: String) -> String? {
        guard var expected = object(text), expected.removeValue(forKey: key) != nil else { return nil }
        let entry = #"""# + key + #""\s*:\s*(?:true|false)"#
        for pattern in [#"[ \t]*"# + entry + #"\s*,[ \t]*\n?"#, #",\s*"# + entry, entry] {
            guard let range = text.range(of: pattern, options: .regularExpression) else { continue }
            let edited = text.replacingCharacters(in: range, with: "")
            if object(edited) == expected { return edited }
        }
        return nil
    }

    private static func object(_ text: String) -> [String: JSONValue]? {
        try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
    }
}
