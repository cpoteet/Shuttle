import Foundation
import ShuttleCore

/// What an `item/commandExecution/requestApproval` asks, in words.
// See docs/notes/implementation-notes.md#codex-command-requests
struct CodexCommandRequest {
    let kind: ApprovalRequest.Kind
    let toolKind: ToolKind
    let isInput: Bool

    init(_ params: JSONValue, commandsByProcess: [String: String]) {
        let reason = params["reason"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let command = params["command"]?.stringValue ?? ""
        isInput = params["networkApprovalContext"]?["host"]?.stringValue == nil && params["kind"] == "writeStdin"
        if let network = params["networkApprovalContext"], let host = network["host"]?.stringValue {
            let address = network["protocol"]?.stringValue.map { "\($0)://\(host)" } ?? host
            toolKind = .other
            kind = .tool(name: "Network access", summary: address,
                         detail: reason ?? "A command wants to connect to this host.", sessionRule: "this host",
                         switchMode: nil)
        } else if isInput {
            let input = Self.input(in: command)
            let target = input.process.map { "\nIt goes to: \(commandsByProcess[$0] ?? "terminal \($0)")" } ?? ""
            toolKind = .command
            kind = .tool(name: "Input to a running command", summary: input.text,
                         detail: (reason ?? "Codex wants to type this into a command that is still running.") + target,
                         sessionRule: "this exact input", switchMode: nil)
        } else {
            let script = CodexItems.displayCommand(command)
            toolKind = .command
            kind = .tool(name: "Command", summary: script, detail: reason ?? Self.likelyReason(for: script),
                         sessionRule: "this exact command", switchMode: nil)
        }
    }

    private static func likelyReason(for script: String) -> String {
        let deletes = forcedDeletes(in: script)
        guard !deletes.isEmpty else { return "Codex didn’t say why it asks." }
        let named = deletes.joined(separator: "; ")
        return "Codex asks before it force-deletes files: "
            + (named.count > longestNaming ? named.prefix(longestNaming) + "…" : named)
    }

    private static let longestNaming = 300

    /// The `rm` calls with a force flag, found by their text alone.
    static func forcedDeletes(in script: String) -> [String] {
        let call = /(?:^|[;&|(){}`]|\b(?:then|do|else|sudo)[ \t])[ \t]*((?:[^\s;&|(){}`]*\/)?rm[ \t](?:\\\n|>&|[^\n;&|])*)/
        return script.matches(of: call.anchorsMatchLineEndings())
            .map { $0.output.1.trimmingCharacters(in: .whitespaces) }
            .filter { delete in
                delete.split(whereSeparator: \.isWhitespace).dropFirst().prefix { $0 != "--" }.contains {
                    $0 == "--force" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("f"))
                }
            }
    }

    /// The text is escaped, so that keys such as Control-C can be seen.
    private static func input(in command: String) -> (text: String, process: String?) {
        guard let words = ShellWords.split(command), words.count == 4, words[0] == "write_stdin" else {
            return (command, nil)
        }
        return (words[3].debugDescription, words[2])
    }
}
