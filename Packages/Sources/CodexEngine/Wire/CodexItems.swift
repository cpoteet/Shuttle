import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#codex-events
enum CodexItems {
    static let resultTextLimit = 100_000

    // MARK: - User messages

    /// The `clientId` when it is a UUID, else the item id (a UUIDv7).
    static func messageID(_ item: JSONValue) -> UUID? {
        if let client = item["clientId"]?.stringValue, let id = UUID(uuidString: client) { return id }
        return item["id"]?.stringValue.flatMap(UUID.init(uuidString:))
    }

    static func userMessage(_ item: JSONValue, turnStart: Date? = nil) -> UserMessage? {
        guard let id = messageID(item) else { return nil }
        var texts: [String] = []
        var skills: [String] = []
        var attachments: [Attachment] = []
        for part in item["content"]?.arrayValue ?? [] {
            switch part["type"]?.stringValue {
            case "text":
                if let text = part["text"]?.stringValue { texts.append(text) }
            case "localImage", "localAudio":
                guard let path = part["path"]?.stringValue else { continue }
                let url = URL(fileURLWithPath: path)
                attachments.append(Attachment(kind: part["type"]?.stringValue == "localImage" ? .image : .file,
                                              name: url.lastPathComponent, mediaType: nil, fileURL: url, data: nil))
            case "skill":
                if let name = part["name"]?.stringValue { skills.append("$" + name) }
            default:
                continue
            }
        }
        let text = texts.isEmpty ? skills.joined(separator: " ") : typed(texts.joined(separator: "\n"), skills: skills)
        let start = item["startedAtMs"]?.numberValue.map { Date(timeIntervalSince1970: $0 / 1000) }
        return UserMessage(id: id, text: text, attachments: attachments, sentAt: start ?? turnStart)
    }

    /// `skills` as `$name`; a `$word` that names none of them was typed that way.
    private static func typed(_ text: String, skills: [String]) -> String {
        let names = Set(skills.map { String($0.dropFirst()) })
        return replacingMarkers(of: SkillMentions.find(in: text, names: names, marker: "$"), in: text, with: "/")
    }

    static func replacingMarkers(of mentions: [SkillMentions.Mention], in text: String, with marker: String) -> String {
        var result = ""
        var end = text.startIndex
        for mention in mentions {
            result += text[end..<mention.range.lowerBound] + marker + mention.name
            end = mention.range.upperBound
        }
        return result + text[end...]
    }

    // MARK: - Tool rows

    static func calls(_ item: JSONValue) -> [ToolCall] {
        guard let id = item["id"]?.stringValue else { return [] }
        switch item["type"]?.stringValue {
        case "commandExecution":
            return [commandCall(id: id, item: item)]
        case "fileChange":
            return changes(item).enumerated().map { index, change in
                ToolCall(id: rowID(id, index), name: "Edit", kind: .edit, summary: change.path, filePath: change.path)
            }
        case "mcpToolCall":
            let name = [item["server"]?.stringValue, item["tool"]?.stringValue].compactMap { $0 }.joined(separator: ".")
            return [ToolCall(id: id, name: name.isEmpty ? "Tool" : name, kind: .other,
                             summary: CodexWorkTitle.stepLabel(item) ?? item["tool"]?.stringValue ?? name,
                             input: prettyJSON(item["arguments"]))]
        case "webSearch":
            let query = item["query"]?.stringValue ?? ""
            return [ToolCall(id: id, name: "Web search", kind: .fetch, summary: query.isEmpty ? "Web search" : query)]
        case "imageGeneration":
            return [ToolCall(id: id, name: "Image", kind: .image, summary: "Generating an image")]
        case "imageView":
            let path = filePath(item["path"]) ?? ""
            return [ToolCall(id: id, name: "View image", kind: .read, summary: path.isEmpty ? "View image" : path,
                             filePath: path.isEmpty ? nil : path)]
        default:
            return []
        }
    }

    /// `decliner`: who to name when the item says it was declined, which is all it says.
    static func results(_ item: JSONValue, isStopped: Bool = false, decliner: Refuser = .unknown) -> [ToolResult] {
        guard let id = item["id"]?.stringValue else { return [] }
        let status = item["status"]?.stringValue
        let refusedBy = status == "declined" ? decliner : nil
        let failed = status == "failed" || refusedBy != nil
        switch item["type"]?.stringValue {
        case "commandExecution":
            let exitCode = CodexUsage.int(item["exitCode"])
            let output = item["aggregatedOutput"]?.stringValue
            return [ToolResult(toolCallID: id, isError: !isStopped && (failed || (exitCode.map { $0 != 0 } ?? false)),
                               text: capped(output), refusedBy: refusedBy,
                               gitActions: GitActions.find(in: displayCommand(item["command"]?.stringValue ?? ""),
                                                           output: output, succeeded: !failed && exitCode == 0))]
        case "fileChange":
            return changes(item).enumerated().map { index, change in
                ToolResult(toolCallID: rowID(id, index), isError: failed, refusedBy: refusedBy,
                           fileChange: failed ? nil : change.fileChange)
            }
        case "mcpToolCall":
            let images = resultImages(item["result"])
            let result = images.isEmpty ? item["result"] : withoutImages(item["result"])
            let text = item["error"]?["message"]?.stringValue ?? item["error"]?.stringValue
                ?? prettyJSON(result) ?? result?.stringValue
            return [ToolResult(toolCallID: id, isError: failed || item["error"].map { !$0.isNull } == true,
                               text: capped(text), images: images, outputs: failed ? [] : publishedSite(item))]
        case "webSearch":
            return [ToolResult(toolCallID: id, isError: false,
                               pageTitles: ToolResult.pageTitles(in: item["results"]?.arrayValue ?? []))]
        case "imageGeneration":
            let image = generatedImage(item)
            let failure = image == nil ? imageFailure(item) : nil
            return [ToolResult(toolCallID: id, isError: failure != nil,
                               text: image == nil ? failure ?? "This image can't be shown." : nil,
                               images: image.map { [$0] } ?? [])]
        case "imageView":
            let image = filePath(item["path"]).flatMap {
                ResultImage.onDisk($0, name: URL(fileURLWithPath: $0).lastPathComponent)
            }
            return [ToolResult(toolCallID: id, isError: false, images: image.map { [$0] } ?? [])]
        default:
            return []
        }
    }

    // See docs/notes/implementation-notes.md#publishing-pages
    static let siteDeployments: Set = [
        "sites.deploy_private_site_version", "sites.deploy_site_version", "sites.get_deployment_status",
        "sites.save_version_and_deploy_private",
    ]

    private static func publishedSite(_ item: JSONValue) -> [ToolOutput] {
        guard item["server"] == "codex_apps", let tool = item["tool"]?.stringValue, siteDeployments.contains(tool),
              let deployment = item["result"]?["structuredContent"], deployment["status"] == "succeeded",
              let url = deployment["url"]?.stringValue.flatMap(URL.init(string:)), url.scheme == "https"
        else { return [] }
        return [.page(url, title: deployment["title"]?.stringValue ?? "Site")]
    }

    // MARK: - Pictures

    private static func filePath(_ value: JSONValue?) -> String? {
        guard let path = value?.stringValue, !path.isEmpty else { return nil }
        return path.hasPrefix("file:") ? URL(string: path)?.path(percentEncoded: false) : path
    }

    private static func generatedImage(_ item: JSONValue) -> Attachment? {
        filePath(item["savedPath"]).flatMap { ResultImage.onDisk($0, name: "Generated image") }
            ?? item["result"]?.stringValue.flatMap {
                ResultImage.stored(base64: $0, mediaType: nil, name: "Generated image")
            }
    }

    private static func imageFailure(_ item: JSONValue) -> String? {
        if item["failure"]?["type"] == "usageLimitExceeded" { return "You've reached your image limit." }
        let hasFailure = item["failure"].map { !$0.isNull } ?? false
        return hasFailure || item["status"] != "completed" ? "The image couldn't be generated." : nil
    }

    private static func resultImages(_ result: JSONValue?) -> [Attachment] {
        let pictures = (result?["content"]?.arrayValue ?? []).filter { $0["type"] == "image" }
        return pictures.enumerated().compactMap { index, picture in
            picture["data"]?.stringValue.flatMap {
                ResultImage.stored(base64: $0, mediaType: picture["mimeType"]?.stringValue, name: "Image \(index + 1)")
            }
        }.uniqued
    }

    /// nil when the pictures were all there was.
    private static func withoutImages(_ result: JSONValue?) -> JSONValue? {
        guard var fields = result?.objectValue else { return result }
        let rest = (fields["content"]?.arrayValue ?? []).filter { $0["type"] != "image" }
        fields["content"] = rest.isEmpty ? nil : .array(rest)
        fields = fields.filter { !$0.value.isNull }
        return fields.isEmpty ? nil : .object(fields)
    }

    static func rowID(_ itemID: String, _ index: Int) -> String {
        index == 0 ? itemID : "\(itemID)#\(index)"
    }

    private static func commandCall(id: String, item: JSONValue) -> ToolCall {
        let command = displayCommand(item["command"]?.stringValue ?? "")
        let action = item["commandActions"]?[0]
        let kind: ToolKind
        let name: String
        switch action?["type"]?.stringValue {
        case "read": (kind, name) = (.read, "Read")
        case "listFiles", "search": (kind, name) = (.search, "Search")
        default: (kind, name) = (.command, "Command")
        }
        let path = kind == .read ? action?["path"]?.stringValue : nil
        return ToolCall(id: id, name: name, kind: kind, summary: firstLine(command) ?? name, filePath: path,
                        input: command.isEmpty ? nil : command)
    }

    // MARK: - File changes

    /// `diff` is as Codex sent it: for `add` the new content, for `delete` the old content, else a unified diff.
    struct Change: Equatable {
        let path: String
        let kind: String
        let diff: String
        let movePath: String?
        let fileChange: FileChange
    }

    static func changes(_ item: JSONValue) -> [Change] {
        (item["changes"]?.arrayValue ?? []).compactMap { entry in
            guard let path = entry["path"]?.stringValue else { return nil }
            let kind = entry["kind"]?["type"]?.stringValue ?? entry["kind"]?.stringValue ?? "update"
            let diff = entry["diff"]?.stringValue ?? ""
            let movePath = entry["kind"]?["move_path"]?.stringValue
            let fileChange = switch kind {
            case "add": FileChange(path: path, isNewFile: true, hunks: wholeFile(diff, as: .added))
            case "delete":
                FileChange(path: path, isNewFile: false, isDeleted: true, hunks: wholeFile(diff, as: .removed))
            default: FileChange(path: movePath ?? path, isNewFile: false, hunks: unifiedHunks(diff))
            }
            return Change(path: path, kind: kind, diff: diff, movePath: movePath, fileChange: fileChange)
        }
    }

    static func proposed(_ change: Change) -> ProposedChange {
        let effect: ProposedChange.Effect = switch change.kind {
        case "add": FileLookup.at(change.path) == .absent ? .create : .overwrite
        case "delete": .delete
        default: change.movePath.map { .move(to: $0) } ?? .edit
        }
        var places = change.kind == "update" ? unifiedHunks(change.diff, marksMissingLineBreaks: true).map(\.lines)
            : change.fileChange.hunks.map(\.lines)
        if places.isEmpty, !change.diff.isEmpty {
            places = [lines(change.diff).map { DiffLine(kind: .context, text: $0) }]
        }
        return ProposedChange(path: change.path, effect: effect,
                              note: change.movePath.flatMap { replacement(movingTo: $0, from: change.path) },
                              places: places)
    }

    /// Codex moves over a file that is there without a word.
    private static func replacement(movingTo target: String, from path: String) -> String? {
        guard !FileLookup.isSameFile(path, target) else { return nil }
        return switch FileLookup.at(target) {
        case .present: "Replaces the file there"
        case .unknown: "May replace a file there"
        case .absent: nil
        }
    }

    static let noFinalLineBreak = "(no line break at the end)"

    static func lines(_ content: String) -> [String] {
        guard !content.isEmpty else { return [] }
        var lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        if content.last?.isNewline == true { lines.removeLast() }
        return lines
    }

    private static func wholeFile(_ content: String, as kind: DiffLine.Kind) -> [DiffHunk] {
        let lines = lines(content)
        guard !lines.isEmpty else { return [] }
        let diffLines = lines.map { DiffLine(kind: kind, text: $0) }
        return kind == .added
            ? [DiffHunk(oldStart: 0, oldLines: 0, newStart: 1, newLines: lines.count, lines: diffLines)]
            : [DiffHunk(oldStart: 1, oldLines: lines.count, newStart: 0, newLines: 0, lines: diffLines)]
    }

    static func unifiedHunks(_ diff: String, marksMissingLineBreaks: Bool = false) -> [DiffHunk] {
        var hunks: [DiffHunk] = []
        var header: (Int, Int, Int, Int)?
        var body: [DiffLine] = []
        func close() {
            if let (oldStart, oldLines, newStart, newLines) = header {
                hunks.append(DiffHunk(oldStart: oldStart, oldLines: oldLines, newStart: newStart, newLines: newLines,
                                      lines: body))
            }
            body = []
        }
        for raw in lines(diff) {
            if raw.hasPrefix("@@") {
                close()
                header = hunkHeader(raw)
                continue
            }
            guard header != nil else { continue }
            switch raw.first {
            case "+": body.append(DiffLine(kind: .added, text: String(raw.dropFirst())))
            case "-": body.append(DiffLine(kind: .removed, text: String(raw.dropFirst())))
            case "\\":
                if marksMissingLineBreaks { body.append(DiffLine(kind: .context, text: noFinalLineBreak)) }
            case " ": body.append(DiffLine(kind: .context, text: String(raw.dropFirst())))
            default: body.append(DiffLine(kind: .context, text: raw))
            }
        }
        close()
        return hunks
    }

    private static func hunkHeader(_ line: String) -> (Int, Int, Int, Int) {
        let ranges = line.split(separator: " ").filter { $0.hasPrefix("-") || $0.hasPrefix("+") }
        func range(_ text: Substring?) -> (Int, Int) {
            guard let text else { return (0, 0) }
            let numbers = text.dropFirst().split(separator: ",").map { Int($0) ?? 0 }
            return (numbers.first ?? 0, numbers.count > 1 ? numbers[1] : 1)
        }
        let old = range(ranges.first { $0.hasPrefix("-") })
        let new = range(ranges.first { $0.hasPrefix("+") })
        return (old.0, old.1, new.0, new.1)
    }

    // MARK: - Questions and plans

    static func questions(_ item: JSONValue) -> [AgentQuestion]? {
        guard item["delivery"]?.stringValue == "async", let list = item["questions"]?.arrayValue,
              !list.isEmpty else { return nil }
        let questions = list.compactMap { entry -> AgentQuestion? in
            guard let title = entry["title"]?.stringValue ?? entry["question"]?.stringValue else { return nil }
            let options = (entry["options"]?.arrayValue ?? []).compactMap { option -> AgentQuestion.Option? in
                guard let label = option.stringValue ?? option["label"]?.stringValue else { return nil }
                return AgentQuestion.Option(label: label, detail: option["description"]?.stringValue)
            }
            return AgentQuestion(question: title, header: nil, options: options, allowsMultiple: false)
        }
        return questions.isEmpty ? nil : questions
    }

    // MARK: - Text

    /// The script of a `zsh -lc …` line as the shell gets it; any other command as sent.
    static func displayCommand(_ command: String) -> String {
        guard let words = ShellWords.split(command), words.count == 3, ["-lc", "-c"].contains(words[1]),
              let shell = words[0].split(separator: "/").last, ["sh", "bash", "zsh", "dash"].contains(shell)
        else { return command }
        return words[2]
    }

    static func display(_ path: String, cwd: String?) -> String {
        guard let cwd, !cwd.isEmpty else { return path }
        let base = cwd.hasSuffix("/") ? cwd : cwd + "/"
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
    }

    static func firstLine(_ text: String) -> String? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isNewline).first.map(String.init)
        return line?.isEmpty == false ? line : nil
    }

    static func capped(_ text: String?) -> String? {
        text.map { $0.count > resultTextLimit ? String($0.prefix(resultTextLimit)) : $0 }
    }

    private static func prettyJSON(_ value: JSONValue?) -> String? {
        guard let value, value.objectValue != nil || value.arrayValue != nil else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) }
    }
}
