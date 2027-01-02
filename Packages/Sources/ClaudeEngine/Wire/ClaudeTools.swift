import Foundation
import ShuttleCore

/// A picture the agent read, with the size its file had.
struct PictureLook {
    let picture: Attachment
    let size: Double?
}

enum ClaudeTools {
    /// Where a call that moves the agent took it.
    static func destination(of line: WireToolResults, call: String?) -> String? {
        guard line.results.count == 1, line.results.first?.isError == false else { return nil }
        return switch call {
        case "EnterWorktree": line.toolUseResult?["worktreePath"]?.stringValue
        case "ExitWorktree": line.toolUseResult?["restoredCwd"]?.stringValue
        default: nil
        }
    }

    static let resultTextLimit = 100_000
    /// The CLI's own, which older sessions used.
    static let checklistTools: Set<String> = ["TaskCreate", "TaskUpdate", "TaskGet", "TaskList"]

    static let agentTools: Set<String> = ["Agent", "Task"]
    /// A subagent's own, which sends its report to the agent that started it.
    static let handbackTool = "SubagentHandback"

    /// The session's own call above a subagent's; `parents` maps a subagent's call to the one that started it.
    static func root(of call: String, in parents: [String: String]) -> String {
        var call = call
        var seen: Set<String> = []
        while seen.insert(call).inserted, let parent = parents[call] { call = parent }
        return call
    }

    static func call(id: String, name: String, input: JSONValue?) -> ToolCall {
        func string(_ key: String) -> String? {
            input?[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        }
        if let drawing = drawing(tool: name, input: input) {
            return ToolCall(id: id, name: "Drawing", kind: .drawing, summary: drawing.title, input: drawing.code)
        }
        switch name {
        case "Read":
            let path = string("file_path")
            return ToolCall(id: id, name: name, kind: .read, summary: path ?? name, filePath: path)
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            let path = string(name == "NotebookEdit" ? "notebook_path" : "file_path")
            return ToolCall(id: id, name: name, kind: .edit, summary: path ?? name, filePath: path)
        case "Bash":
            let command = input?["command"]?.stringValue
            return ToolCall(id: id, name: name, kind: .command, summary: command.flatMap(firstLine) ?? name,
                            input: command)
        case "Grep", "Glob":
            return ToolCall(id: id, name: name, kind: .search, summary: string("pattern") ?? name)
        case "WebFetch", "WebSearch":
            return ToolCall(id: id, name: name, kind: .fetch, summary: string("url") ?? string("query") ?? name)
        case _ where agentTools.contains(name):
            return ToolCall(id: id, name: name, kind: .subagent, summary: string("description") ?? name,
                            input: input?["prompt"]?.stringValue)
        case handbackTool:
            return ToolCall(id: id, name: name, kind: .other, summary: name, input: string("message"))
        case "SendUserFile":
            return ToolCall(id: id, name: name, kind: .sentFiles, summary: string("caption") ?? name,
                            input: prettyJSON(input))
        case "AskUserQuestion":
            return ToolCall(id: id, name: name, kind: .question, summary: name)
        case "ExitPlanMode", "EnterPlanMode":
            return ToolCall(id: id, name: name, kind: .plan, summary: name)
        case ClaudeChecklistTool.fullName:
            return ToolCall(id: id, name: name, kind: .checklist, summary: ClaudeChecklistTool.name)
        case ClaudeMacAppsTool.fullName:
            let summary = ClaudeMacAppsTool.title(input) ?? ClaudeMacAppsTool.shownName
            return ToolCall(id: id, name: ClaudeMacAppsTool.shownName, kind: .other, summary: summary,
                            input: string("code"))
        case _ where checklistTools.contains(name):
            return ToolCall(id: id, name: name, kind: .checklist, summary: string("subject") ?? name)
        default:
            return ToolCall(id: id, name: name, kind: .other, summary: name, input: prettyJSON(input))
        }
    }

    /// nil for tools that do not edit files and for results that cannot be read.
    static func fileChange(toolName: String, input: JSONValue?, result: JSONValue?) -> FileChange? {
        guard ["Edit", "MultiEdit", "Write"].contains(toolName), let result, result.objectValue != nil else {
            return nil
        }
        guard let path = result["filePath"]?.stringValue ?? input?["file_path"]?.stringValue, !path.isEmpty else {
            return nil
        }
        let type = result["type"]?.stringValue
        if toolName == "Write" && type == "create" {
            return FileChange(path: path, isNewFile: true, hunks: createdHunk(result["content"]?.stringValue ?? ""))
        }
        guard toolName != "Write" || type == "update", let patch = result["structuredPatch"]?.arrayValue else {
            return nil
        }
        return FileChange(path: path, isNewFile: false, hunks: patch.compactMap(hunk))
    }

    // See docs/notes/implementation-notes.md#changes-made-by-commands
    static func commandChanges(toolName: String, result: JSONValue?) -> [FileChange] {
        guard toolName == "Bash", let report = result?["bashEditDiff"] else { return [] }
        let names = (report["changedFiles"]?.arrayValue ?? []).compactMap(\.stringValue)
        let created = Set((report["createdFiles"]?.arrayValue ?? []).compactMap(\.stringValue))
        let counts = report["changedLines"]?.arrayValue ?? []
        let shown = (report["files"]?.arrayValue ?? []).compactMap { file -> FileChange? in
            guard let path = file["filePath"]?.stringValue, !path.isEmpty else { return nil }
            return FileChange(path: path, isNewFile: file["created"]?.boolValue == true || created.contains(path),
                              isDeleted: file["deleted"]?.boolValue == true, isFromCommand: true,
                              hunks: (file["hunks"]?.arrayValue ?? []).compactMap(hunk))
        }
        let shownPaths = Set(shown.map(\.path))
        return shown + names.enumerated().filter { !shownPaths.contains($1) }.map { index, path in
            let lines = counts.count == names.count
                ? both(counts[index]["added"]?.numberValue, counts[index]["removed"]?.numberValue) : nil
            return FileChange(path: path, isNewFile: created.contains(path), isFromCommand: true, hunks: [],
                              lineCount: lines.map { .totals(added: Int($0), removed: Int($1)) } ?? .unknown)
        }
    }

    // See docs/notes/implementation-notes.md#git-in-the-work-line
    static func gitActions(toolName: String, input: JSONValue?, wire: WireToolResult,
                           result: JSONValue?) -> [GitAction] {
        let isInBackground = input?["run_in_background"]?.boolValue == true || result?["backgroundTaskId"] != nil
        guard toolName == "Bash", !isInBackground, let command = input?["command"]?.stringValue else { return [] }
        return GitActions.find(in: command, output: resultText(wire.content), succeeded: !wire.isError)
    }

    static func outputs(toolName: String, input: JSONValue?, content: JSONValue?, result: JSONValue?,
                        looks: [String: PictureLook] = [:]) -> [ToolOutput] {
        if let drawing = drawing(tool: toolName, input: input) {
            return [.drawing(title: drawing.title, code: drawing.code)]
        }
        switch name(ofServerTool: toolName) ?? toolName {
        case "SendUserFile":
            let sizes = Dictionary((result?["attachments"]?.arrayValue ?? []).compactMap { sent in
                both(sent["path"]?.stringValue, sent["size"]?.numberValue)
            }, uniquingKeysWith: { first, _ in first })
            return (input?["files"]?.arrayValue ?? []).compactMap(\.stringValue).map { path in
                .file(path: path, copy: looks[path].map { look in
                    SavedCopy(picture: look.picture, isEarlier: both(look.size, sizes[path]).map { $0 != $1 } ?? false)
                })
            }
        case "Artifact":
            return page(result).map { [$0] } ?? []
        case "publish_files", "publish_version", "edit_version", "create_from_type":
            let answers = resultText(content).map { $0.split(separator: "\n") } ?? []
            return answers.lazy.compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
                .compactMap(page).first.map { [$0] } ?? []
        default:
            return []
        }
    }

    static func pageTitles(toolName: String, result: JSONValue?) -> [URL: String] {
        guard toolName == "WebSearch" else { return [:] }
        return ToolResult.pageTitles(in: (result?["results"]?.arrayValue ?? [])
            .flatMap { $0["content"]?.arrayValue ?? [] })
    }

    // See docs/notes/implementation-notes.md#drawings
    private static func drawing(tool: String, input: JSONValue?) -> (title: String, code: String)? {
        guard name(ofServerTool: tool) == "show_widget", let code = input?["widget_code"]?.stringValue,
              !code.allSatisfy(\.isWhitespace) else { return nil }
        let words = (input?["title"]?.stringValue ?? "").replacing("_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (words.isEmpty ? "Drawing" : words.prefix(1).uppercased() + words.dropFirst(), code)
    }

    private static func name(ofServerTool name: String) -> String? {
        name.hasPrefix("mcp__") ? name.range(of: "__", options: .backwards).map { String(name[$0.upperBound...]) } : nil
    }

    private static func page(_ answer: JSONValue?) -> ToolOutput? {
        guard let address = answer?["url"]?.stringValue, let url = URL(string: address), url.scheme == "https",
              url.path.contains("/artifact/") else { return nil }
        return .page(url, title: answer?["title"]?.stringValue ?? "Artifact")
    }

    private static func both<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
        if let a, let b { (a, b) } else { nil }
    }

    static func resultImages(_ content: JSONValue?) -> [Attachment] {
        let sources = (content?.arrayValue ?? []).filter { $0["type"] == "image" }.compactMap { $0["source"] }
        return sources.enumerated().compactMap { index, source in
            source["data"]?.stringValue.flatMap {
                ResultImage.stored(base64: $0, mediaType: source["media_type"]?.stringValue,
                                   name: "Image \(index + 1)")
            }
        }.uniqued
    }

    static func resultText(_ content: JSONValue?) -> String? {
        let text: String?
        switch content {
        case .string(let value):
            text = value
        case .array(let blocks):
            let texts = blocks.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }
            text = texts.isEmpty ? nil : texts.joined(separator: "\n")
        default:
            text = nil
        }
        return text.map { $0.count > resultTextLimit ? String($0.prefix(resultTextLimit)) : $0 }
    }

    /// The live stream lists decisions in `meta`; a saved line holds its own in `saved`.
    static func refuser(toolCallID: String, meta: JSONValue?, saved: JSONValue?) -> Refuser? {
        let entry = meta?.arrayValue?.first { $0["id"]?.stringValue == toolCallID }
        guard let decision = entry?["permission_decision"] ?? saved,
              decision["decision"]?.stringValue == "reject" else { return nil }
        return switch decision["source"]?.stringValue {
        case "user_reject": .user
        case "config": .agent
        case "hook": .hook
        default: .unknown
        }
    }

    // MARK: - Helpers

    static func firstLine(_ text: String) -> String? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isNewline).first.map(String.init)
        return line?.isEmpty == false ? line : nil
    }

    private static func prettyJSON(_ input: JSONValue?) -> String? {
        guard let input, input.objectValue?.isEmpty == false else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(input)).flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func createdHunk(_ content: String) -> [DiffHunk] {
        guard !content.isEmpty else { return [] }
        var lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if content.last?.isNewline == true { lines.removeLast() }
        return [DiffHunk(oldStart: 0, oldLines: 0, newStart: 1, newLines: lines.count,
                         lines: lines.map { DiffLine(kind: .added, text: $0) })]
    }

    private static func hunk(_ value: JSONValue) -> DiffHunk? {
        guard value.objectValue != nil else { return nil }
        func number(_ key: String) -> Int { value[key]?.numberValue.flatMap { Int(exactly: $0) } ?? 0 }
        let lines = (value["lines"]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap(diffLine) }
        return DiffHunk(oldStart: number("oldStart"), oldLines: number("oldLines"), newStart: number("newStart"),
                        newLines: number("newLines"), lines: lines)
    }

    /// Lines starting `\` ("No newline at end of file") are dropped.
    private static func diffLine(_ raw: String) -> DiffLine? {
        switch raw.first {
        case "+": DiffLine(kind: .added, text: String(raw.dropFirst()))
        case "-": DiffLine(kind: .removed, text: String(raw.dropFirst()))
        case " ": DiffLine(kind: .context, text: String(raw.dropFirst()))
        case "\\": nil
        default: DiffLine(kind: .context, text: raw)
        }
    }
}
