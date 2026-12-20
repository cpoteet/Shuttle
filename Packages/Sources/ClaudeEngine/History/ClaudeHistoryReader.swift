// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcCore/CLISession/CLISessionStore.swift, Apache License 2.0. Changed: logic only (400-line title sniff, envelope prefixes), rewritten to read HistoryEntry values.

import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#reading-the-clis-session-history
struct ClaudeHistoryReader {
    static let untitled = "New session"
    private static let titleLength = 80
    private static let headLines = 400
    private static let tailBytes = 64 * 1024
    private static let titles = StampedCache<FileStamp, String>()

    private var mapper = ClaudeEventMapper()
    private var entries: [HistoryEntry] = []
    private var openTurn: OpenTurn?
    private var compactionHeld = false
    private var localOutputs = 0
    private let decoder = JSONDecoder()

    static func entries(from data: Data) -> [HistoryEntry] {
        var reader = ClaudeHistoryReader()
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            reader.read(Data(line))
        }
        reader.releaseCompaction()
        reader.closeTurn()
        return reader.entries
    }

    /// Newest first; a session found in several directories is listed once, from its newest file.
    static func sessions(from files: [ClaudeProjectDirectory.SessionFile], folder: URL) -> [SessionSummary] {
        var newest: [String: SessionSummary] = [:]
        for file in files {
            if let known = newest[file.id], known.updatedAt >= file.modified { continue }
            let title = titles.value(for: file.url.path, stamp: file.stamp) { (title(of: file.url), keep: true) }
            newest[file.id] = SessionSummary(id: file.id, engine: .claude, folder: folder, title: title,
                                             updatedAt: file.modified)
        }
        return newest.values.sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id }
    }

    static func title(of file: URL) -> String {
        var customTitle: String?
        var aiTitle: String?
        var firstMessage: String?
        let decoder = JSONDecoder()
        func visit(_ line: Data, inHead: Bool) {
            if line.range(of: Data("-title".utf8)) != nil, let titled = try? decoder.decode(TitleLine.self, from: line) {
                switch titled.type {
                case "custom-title": customTitle = titled.customTitle ?? customTitle
                case "ai-title": aiTitle = titled.aiTitle ?? aiTitle
                default: break
                }
            }
            guard inHead, firstMessage == nil, line.range(of: Data(#""user""#.utf8)) != nil,
                  let head = try? decoder.decode(HistoryLine.self, from: line),
                  case .message(let text) = classify(head) else { return }
            firstMessage = oneLine(text)
        }
        JSONLines.forEachLine(of: file, limit: headLines) { visit($0, inHead: true); return true }
        JSONLines.wholeLines(inLast: tailBytes, of: file).forEach { visit($0, inHead: false) }
        return customTitle ?? aiTitle ?? firstMessage ?? untitled
    }

    // MARK: - Lines

    private mutating func read(_ line: Data) {
        guard let head = try? decoder.decode(HistoryLine.self, from: line) else { return }
        guard !head.isSidechain, !head.isMeta else { return }
        switch head.type {
        case "user":
            switch Self.classify(head) {
            case .message(let text):
                startTurn(.user, at: head.timestamp)
                let id = head.uuid.flatMap(UUID.init(uuidString:)) ?? UUID()
                entries += [.userMessage(id: id, text: text), .event(.userMessage(id: id, delivery: .started))]
                releaseCompaction()
            case .agentTurn:
                startTurn(.agent, at: head.timestamp)
                releaseCompaction()
            case .toolResults:
                mapThroughMapper(line, at: head.timestamp)
                note(head.timestamp)
            case .interruption:
                openTurn?.interrupted = true
                note(head.timestamp)
            case .commandOutput:
                note(head.timestamp)
            case .skipped:
                break
            }
        case "assistant":
            mapThroughMapper(line, at: head.timestamp)
            note(head.timestamp)
        case "system" where head.subtype == "compact_boundary":
            compactionHeld = true
        case "system" where head.subtype == "local_command":
            guard let output = head.systemContent.flatMap({ Self.inner("local-command-stdout", of: $0) })?
                .trimmingCharacters(in: .whitespacesAndNewlines), !output.isEmpty else { return }
            if openTurn == nil { startTurn(.agent, at: head.timestamp) }
            releaseCompaction()
            localOutputs += 1
            entries.append(.event(.assistantText(messageID: "local-command-\(localOutputs)", text: output)))
            note(head.timestamp)
        default:
            break
        }
    }

    /// Only thread rows are kept: turns are the reader's, since history has no `result` lines.
    private mutating func mapThroughMapper(_ line: Data, at timestamp: Date?) {
        let events = mapper.map(line: line).filter {
            switch $0 {
            case .assistantText, .thinking, .toolCall, .toolResult: true
            default: false
            }
        }
        guard !events.isEmpty else { return }
        if openTurn == nil { startTurn(.agent, at: timestamp) }
        releaseCompaction()
        entries += events.map(HistoryEntry.event)
    }

    // MARK: - Turns

    private struct OpenTurn {
        var first: Date?
        var last: Date?
        var interrupted = false
    }

    private mutating func startTurn(_ origin: TurnOrigin, at timestamp: Date?) {
        closeTurn()
        entries.append(.event(.turnStarted(origin)))
        openTurn = OpenTurn(first: timestamp, last: timestamp)
    }

    /// The boundary line is written before the `/compact` line, so its notice waits for the turn it belongs to.
    private mutating func releaseCompaction() {
        guard compactionHeld else { return }
        compactionHeld = false
        entries.append(.event(.compacted))
    }

    private mutating func note(_ timestamp: Date?) {
        guard let timestamp, var turn = openTurn else { return }
        if turn.first == nil { turn.first = timestamp }
        turn.last = timestamp
        openTurn = turn
    }

    /// Lines are not always in time order, so a duration is never negative.
    private mutating func closeTurn() {
        guard let turn = openTurn else { return }
        var durationMs = 0
        if let first = turn.first, let last = turn.last {
            durationMs = max(0, Int((last.timeIntervalSince(first) * 1000).rounded()))
        }
        entries.append(.event(.turnFinished(TurnUsage(inputTokens: 0, outputTokens: 0, cacheCreationTokens: 0,
                                                      cacheReadTokens: 0, durationMs: durationMs,
                                                      outcome: turn.interrupted ? .interrupted : .completed))))
        openTurn = nil
    }

    // MARK: - User lines

    private enum UserLine: Equatable {
        case message(String)
        case agentTurn
        case toolResults
        case interruption
        /// A command's stdout or stderr: not shown, but it ends the command's turn.
        case commandOutput
        case skipped
    }

    private static let skippedPrefixes = ["<local-command-", "<system-reminder>", "<artifact-"]

    private static func classify(_ line: HistoryLine) -> UserLine {
        guard line.type == "user", !line.isSidechain, !line.isMeta, !line.isCompactSummary else { return .skipped }
        if line.hasToolResult { return .toolResults }
        guard let text = line.userText else { return .skipped }
        let start = text.drop { $0.isWhitespace }
        if start.isEmpty { return .skipped }
        if start.hasPrefix("<task-notification>") { return .agentTurn }
        if start.hasPrefix("[Request interrupted by user") { return .interruption }
        if start.hasPrefix("<command-name>") || start.hasPrefix("<command-message>") {
            return command(text).map(UserLine.message) ?? .skipped
        }
        if start.hasPrefix("<local-command-stdout>") || start.hasPrefix("<local-command-stderr>") {
            return .commandOutput
        }
        if skippedPrefixes.contains(where: { start.hasPrefix($0) }) { return .skipped }
        return .message(text)
    }

    /// `/name args`, from the CLI's `<command-name>` and `<command-args>` tags.
    private static func command(_ text: String) -> String? {
        guard let name = inner("command-name", of: text)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        let slashed = name.hasPrefix("/") ? name : "/" + name
        let args = inner("command-args", of: text)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return args.isEmpty ? slashed : slashed + " " + args
    }

    private static func inner(_ tag: String, of text: String) -> String? {
        guard let open = text.range(of: "<\(tag)>"),
              let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound])
    }

    private static func oneLine(_ text: String) -> String {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(maxSplits: 1, whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return String(line.prefix(titleLength))
    }
}

// MARK: - Wire shapes of the history file (field names follow the CLI's JSON)

private struct TitleLine: Decodable {
    let type: String?
    let customTitle: String?
    let aiTitle: String?
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = container.lenient(String.self, forKey: .type)
        customTitle = container.lenient(String.self, forKey: .customTitle).flatMap(Self.nonBlank)
        aiTitle = container.lenient(String.self, forKey: .aiTitle).flatMap(Self.nonBlank)
    }
    enum CodingKeys: String, CodingKey { case type, customTitle, aiTitle }

    private static func nonBlank(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// The fields the reader routes by; the mapper decodes assistant and tool-result lines itself.
private struct HistoryLine: Decodable {
    let type: String
    let subtype: String?
    let uuid: String?
    let timestamp: Date?
    let isSidechain: Bool
    let isMeta: Bool
    let isCompactSummary: Bool
    let userText: String?
    let hasToolResult: Bool
    let systemContent: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        subtype = container.lenient(String.self, forKey: .subtype)
        uuid = container.lenient(String.self, forKey: .uuid)
        timestamp = container.lenient(String.self, forKey: .timestamp).flatMap(WireTimestamp.parse)
        isSidechain = container.lenient(Bool.self, forKey: .isSidechain) ?? false
        isMeta = container.lenient(Bool.self, forKey: .isMeta) ?? false
        isCompactSummary = container.lenient(Bool.self, forKey: .isCompactSummary) ?? false
        systemContent = type == "system" ? container.lenient(String.self, forKey: .content) : nil
        let message = type == "user" ? container.lenient(Message.self, forKey: .message) : nil
        userText = message?.text
        hasToolResult = message?.hasToolResult ?? false
    }
    enum CodingKeys: String, CodingKey {
        case type, subtype, uuid, timestamp, isSidechain, isMeta, isCompactSummary, content, message
    }

    struct Message: Decodable {
        let text: String?
        let hasToolResult: Bool
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let string = container.lenient(String.self, forKey: .content) {
                text = string
                hasToolResult = false
                return
            }
            let blocks = container.lossyArray(of: Block.self, forKey: .content)?.elements ?? []
            let texts = blocks.compactMap { $0.type == "text" ? $0.text : nil }
            text = texts.isEmpty ? nil : texts.joined(separator: "\n\n")
            hasToolResult = blocks.contains { $0.type == "tool_result" }
        }
        enum CodingKeys: String, CodingKey { case content }
    }

    struct Block: Decodable {
        let type: String?
        let text: String?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = container.lenient(String.self, forKey: .type)
            text = container.lenient(String.self, forKey: .text)
        }
        enum CodingKeys: String, CodingKey { case type, text }
    }
}
