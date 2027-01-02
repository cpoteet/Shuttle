import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#mac-apps-for-claude
enum ClaudeMacAppsTool {
    static let name = "use_mac_apps"
    static let fullName = "mcp__\(ClaudeShuttleTools.server)__\(name)"
    static let shownName = "Computer use"

    static func step(_ arguments: JSONValue?) -> AppControlStep? {
        guard let code = arguments?["code"]?.stringValue, !code.allSatisfy(\.isWhitespace) else { return nil }
        return AppControlStep(title: title(arguments) ?? "Using a Mac app", code: code)
    }

    static func title(_ arguments: JSONValue?) -> String? {
        arguments?["title"]?.stringValue.flatMap(ClaudeTools.firstLine)
    }

    static func content(_ answer: AppControlAnswer) -> JSONValue {
        let parts: [JSONValue] = answer.parts.map { part in
            switch part {
            case .text(let text): ["type": "text", "text": .string(text)]
            case .picture(let data, let type): ["type": "image", "data": .string(data), "mimeType": .string(type)]
            }
        }
        return ["content": .array(parts), "isError": .bool(answer.isError)]
    }

    /// `usage`: how the code is written, from whoever runs it.
    static func definition(usage: String) -> JSONValue {
        [
            "name": .string(name),
            "description": .string([purpose, usage, rules].joined(separator: "\n\n")),
            "inputSchema": [
                "type": "object",
                "properties": [
                    "title": ["type": "string", "description": .string(
                        "A few words on what this does, such as \"Opening Calculator\". The user sees it.")],
                    "code": ["type": "string"],
                ],
                "required": ["title", "code"],
                "additionalProperties": false,
            ],
            "_meta": ["anthropic/alwaysLoad": true],
        ]
    }

    private static let purpose = """
        Read and work the apps on this Mac: their windows, menus, buttons and text fields. The user turned this on for \
        this session because they want their real apps used. When a step has to happen in an app, use this, not \
        AppleScript, screenshots from the command line or a virtual machine. When a file, a command or another tool \
        does the job without an app, use that.
        """
    private static let rules = """
        Put several steps in one call when you know them, but at most 8 clicks, entries and looks: the user's \
        permission is checked for each, and a call with more fails with some of them done. The user may be asked about \
        each new app. If they say no, go on without it.
        """
}
