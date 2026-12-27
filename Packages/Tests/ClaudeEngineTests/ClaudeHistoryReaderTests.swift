import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// History shapes of slash commands and attachments (spike Q12 §1, §3), read straight from the fixtures.
@MainActor
@Suite struct ClaudeHistoryReaderTests {
    private static func fixture(_ name: String, _ ext: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private static func history(_ name: String) throws -> SessionModel {
        loaded(ClaudeHistoryReader.entries(from: try fixture(name, "jsonl")))
    }

    private static func loaded(_ entries: [HistoryEntry]) -> SessionModel {
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        model.loadHistory(entries)
        return model
    }

    private static func lines(_ objects: [[String: Any]]) throws -> Data {
        var data = Data()
        for object in objects {
            data += try JSONSerialization.data(withJSONObject: object)
            data.append(0x0A)
        }
        return data
    }

    // MARK: - Search

    @Test func whatASearchFindsIsAnItemOfTheThread() throws {
        var found = 0
        for url in try #require(Bundle.module.urls(forResourcesWithExtension: "jsonl", subdirectory: "Fixtures")) {
            let entries = ClaudeHistoryReader.entries(from: try Data(contentsOf: url))
            let passages = SearchPassage.all(in: entries)
            let items = Set(Self.loaded(entries).items.map(\.id))
            #expect(Set(passages.map(\.itemID)).isSubset(of: items), "\(url.lastPathComponent)")
            found += passages.count
        }
        #expect(found > 50)
    }

    /// A session that is still open shows the live one, and the index has the saved one.
    @Test func aCommandsAnswerHasOneIDLiveAndSaved() throws {
        func answers(_ events: [EngineEvent]) -> [String] {
            events.compactMap { if case .commandOutput(let id, _) = $0 { id } else { nil } }
        }
        let live = try String(decoding: Self.fixture("claude-history-session-live", "ndjson"), as: UTF8.self)
            .split(separator: "\n").flatMap { line -> [EngineEvent] in
                guard case .commandOutput(let id, let text) = ClaudeWireEvent.decode(Data(line.utf8)) else { return [] }
                return [.commandOutput(id: id, text: text)]
            }
        let saved = ClaudeHistoryReader.entries(from: try Self.fixture("claude-history-session", "jsonl"))
            .compactMap { if case .event(let event) = $0 { event } else { nil } }
        #expect(!answers(live).isEmpty)
        #expect(Set(answers(live)).isSubset(of: answers(saved)))
    }

    // MARK: - Live, replayed as Shuttle records it

    /// The command names the replayed session's catalog routes.
    private static let commandNames: Set<String> = ["compact", "context", "usage", "model", "fast", "clear", "config",
                                                    "init", "review", "help", "status", "permissions", "memory",
                                                    "add-dir"]

    /// A `.sent` user line as the `UserMessage` Shuttle records, its blocks read without the reader's decoder.
    private static func sentMessage(_ object: [String: Any]) throws -> UserMessage? {
        guard object["type"] as? String == "user", let uuid = object["uuid"] as? String,
              let content = (object["message"] as? [String: Any])?["content"] else { return nil }
        var text = ""
        var attachments: [ShuttleCore.Attachment] = []
        if let string = content as? String {
            text = string
        } else if let blocks = content as? [[String: Any]] {
            var counts: [ShuttleCore.Attachment.Kind: Int] = [:]
            for block in blocks {
                let kind: ShuttleCore.Attachment.Kind
                switch block["type"] as? String {
                case "text":
                    text = [text, block["text"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
                    continue
                case "image": kind = .image
                case "document": kind = .document
                default: continue
                }
                counts[kind, default: 0] += 1
                let source = block["source"] as? [String: Any]
                attachments.append(ShuttleCore.Attachment(kind: kind, name: "sent \(counts[kind]!)",
                                              mediaType: source?["media_type"] as? String, fileURL: nil, data: nil))
            }
        }
        let name = text.hasPrefix("/") ? text.dropFirst().prefix { !$0.isWhitespace } : ""
        return UserMessage(id: try #require(UUID(uuidString: uuid)), text: text, attachments: attachments,
                           isCommand: commandNames.contains(String(name)))
    }

    private static func live(_ name: String) throws -> SessionModel {
        let model = SessionModel(now: { Date(timeIntervalSince1970: 0) })
        var mapper = ClaudeEventMapper()
        var sends = try FixtureLine.lines(name + ".sent").compactMap { line in
            try (JSONSerialization.jsonObject(with: line) as? [String: Any]).flatMap(sentMessage)
        }
        for line in try FixtureLine.lines(name) {
            if let next = sends.first,
               String(decoding: line, as: UTF8.self).contains(next.id.uuidString.lowercased()) {
                model.recordUserMessage(next)
                mapper.userMessageSent(id: next.id.uuidString.lowercased()).forEach(model.apply)
                sends.removeFirst()
            }
            mapper.map(line: line).forEach(model.apply)
        }
        #expect(sends.isEmpty)
        return model
    }

    // MARK: - Denials

    @Test func aRefusedCallIsStillDeniedAfterReopening() throws {
        let data = try Self.lines([
            ["type": "assistant", "uuid": "a-1", "timestamp": "2026-01-05T10:00:00.000Z",
             "message": ["id": "msg_made_up", "content": [["type": "tool_use", "id": "toolu_made_up", "name": "Write",
                                                           "input": ["file_path": "/made/up/a.md", "content": "a"]]]]],
            ["type": "user", "uuid": "u-1", "timestamp": "2026-01-05T10:00:01.000Z",
             "toolUseResult": "User rejected tool use", "toolDenialKind": "user-rejected",
             "permissionDecision": ["decision": "reject", "source": "user_reject", "reasonCode": "workingDir"],
             "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "toolu_made_up",
                                                      "is_error": true, "content": "Not that one."]]]],
        ])
        let results = ClaudeHistoryReader.entries(from: data).compactMap {
            if case .event(.toolResult(let result)) = $0 { result } else { nil }
        }
        #expect(results == [ToolResult(toolCallID: "toolu_made_up", isError: true, text: "Not that one.",
                                       refusedBy: .user)])
    }

    // MARK: - Rows

    private struct Row: Equatable, CustomStringConvertible {
        var kind: String
        var text: String
        var description: String { "\(kind): \(text.prefix(60))" }
    }

    private static func rows(_ model: SessionModel) -> [Row] {
        model.items.compactMap { item in
            switch item {
            case .user(let message): Row(kind: "user", text: message.text)
            case .assistant(_, let text): Row(kind: "assistant", text: text)
            case .commandOutput(_, let text): Row(kind: "commandOutput", text: text)
            case .session(let line): Row(kind: "session", text: line.text)
            case .thinking, .tool, .notice: nil
            }
        }
    }

    private static func message(_ text: String, in model: SessionModel) -> UserMessage? {
        model.items.lazy.compactMap { if case let .user(message) = $0, message.text == text { message } else { nil } }
            .first
    }

    private static func turn(of message: UserMessage, in model: SessionModel) throws -> TurnRecord {
        try #require(model.turns.first { $0.userMessageID == message.id })
    }

    /// The message's turn's rows; the message itself is not one of them.
    private static func turnItems(of text: String, in model: SessionModel) throws -> [ThreadItem] {
        model.items(of: try turn(of: try #require(message(text, in: model)), in: model))
    }

    // MARK: - Slash commands

    /// The history fixture's `/context` output was trimmed by the scrub, so only its start is compared.
    private static func comparable(_ rows: [Row]) -> [Row] {
        rows.enumerated().map { index, row in
            guard row.kind == "commandOutput", index > 0, rows[index - 1].text == "/context" else { return row }
            return Row(kind: row.kind, text: String(row.text.prefix("## Context Usage".count)))
        }
    }

    /// Each turn's origin, its user text and the kinds of its rows.
    private static func turnShapes(_ model: SessionModel) -> [String] {
        model.turns.map { turn in
            let user = turn.userMessageID.flatMap { id in
                model.items.lazy.compactMap { if case let .user(message) = $0, message.id == id { message.text } else { nil } }
                    .first
            }
            let kinds = model.items(of: turn).compactMap { item -> String? in
                switch item {
                case .assistant: "assistant"
                case .commandOutput: "commandOutput"
                case .notice(_, let kind, _): "notice \(kind)"
                case .tool: "tool"
                case .session(let line): "session \(line.kind)"
                case .user, .thinking: nil
                }
            }
            return "\(turn.origin) \(user ?? "-"): \(kinds.joined(separator: ", "))"
        }
    }

    @Test func slashCommandsLiveEqualsHistory() throws {
        let liveModel = try Self.live("claude-slash-commands")
        let historyModel = try Self.history("claude-history-slash-commands")
        #expect(Self.turnShapes(liveModel) == Self.turnShapes(historyModel))
        #expect(Self.turnShapes(historyModel).count == 16)
        let live = Self.rows(liveModel)
        let history = Self.rows(historyModel)
        #expect(Self.comparable(live) == Self.comparable(history))
        let flagged = { (model: SessionModel) in
            Set(model.items.compactMap { if case let .user(message) = $0, message.isCommand { message.text } else { nil } })
        }
        #expect(flagged(historyModel).subtracting(flagged(liveModel)) == ["/hello world", "/echo-skill banana"])
        #expect(flagged(liveModel).isSubset(of: flagged(historyModel)))
        #expect(history.filter { $0.kind == "commandOutput" }.count == 9)
        #expect(history.contains(Row(kind: "commandOutput", text: "Set model to `Sonnet 5.5` for this session only")))
        #expect(history.first { $0.kind == "user" && $0.text == "/context" } != nil)
    }

    @Test func historyCommandsAreMarkedAsCommands() throws {
        let model = try Self.history("claude-history-slash-commands")
        for command in ["/context", "/help", "/model", "/model sonnet", "/config", "/permissions", "/hello world",
                        "/echo-skill banana", "/compact", "/clear"] {
            #expect(Self.message(command, in: model)?.isCommand == true, "\(command)")
        }
        #expect(Self.message("/nosuchcommand", in: model)?.isCommand == false)
        #expect(Self.message("Reply with exactly: hi", in: model)?.isCommand == false)
    }

    @Test func localCommandOutputIsCommandOutput() throws {
        let model = try Self.history("claude-history-slash-commands")
        let items = try Self.turnItems(of: "/model sonnet", in: model)
        #expect(items.count == 1)
        guard case .commandOutput(_, let text) = items.last else {
            Issue.record("no command output in the /model turn")
            return
        }
        #expect(text == "Set model to `Sonnet 5.5` for this session only")
        #expect(model.turns.allSatisfy { $0.outcome == .completed })
    }

    @Test func unavailableCommandShape() throws {
        let model = try Self.history("claude-history-slash-commands")
        for name in ["help", "permissions", "status", "memory"] {
            let message = try #require(Self.message("/" + name, in: model))
            #expect(message.isCommand)
            let turn = try Self.turn(of: message, in: model)
            #expect(turn.origin == .user)
            let items = model.items(of: turn)
            #expect(items.count == 1)
            guard case .commandOutput(_, let text) = items.last else {
                Issue.record("no command output for /\(name)")
                continue
            }
            #expect(text == "/\(name) isn't available in this environment.")
        }
        #expect(!Self.rows(model).contains { $0.kind == "assistant" && $0.text.contains("isn't available") })
    }

    @Test func promptCommandSkipsExpandedPrompt() throws {
        let model = try Self.history("claude-history-slash-commands")
        for (command, reply) in [("/hello world", "HELLO world"), ("/echo-skill banana", "ECHO BANANA")] {
            #expect(Self.message(command, in: model)?.isCommand == true)
            let rows = try Self.turnItems(of: command, in: model).compactMap { item -> String? in
                switch item {
                case .user(let message): "user " + message.text
                case .assistant(_, let text): "assistant " + text
                default: nil
                }
            }
            #expect(rows == ["assistant " + reply])
        }
        #expect(!Self.rows(model).contains {
            $0.text.contains("Reply with exactly: HELLO") || $0.text.contains("Base directory for this skill")
        })
    }

    @Test func compactOutputIsOneNotice() throws {
        let model = try Self.history("claude-history-slash-commands")
        let notices = model.items.filter { if case .notice(_, .compacted, _) = $0 { true } else { false } }
        #expect(notices.count == 1)
        let compact = try #require(Self.message("/compact", in: model))
        #expect(compact.isCommand)
        let items = try Self.turnItems(of: "/compact", in: model)
        #expect(items.map(\.id) == notices.map(\.id))
        #expect(!Self.rows(model).contains { $0.text.contains("Compacted") })
    }

    // MARK: - Attachments

    private static let attachmentMessages = [
        "03acdc74-e1ae-4e46-bcd4-9db7412c991c",
        "ba54f5fc-48ac-4b2b-9f38-58b7f56ef7c1",
        "5a9283c7-7ebb-42ac-a3c6-0e3343113b74",
        "7f5592f6-c77b-4e81-a668-7618e1992648",
    ]

    private struct Sent: Equatable {
        var text: String
        var kinds: [ShuttleCore.Attachment.Kind: Int]
        var reply: [String]
    }

    private static func sent(_ id: String, in model: SessionModel) throws -> Sent {
        let uuid = try #require(UUID(uuidString: id))
        let message = try #require(model.items.lazy.compactMap {
            if case let .user(message) = $0, message.id == uuid { message } else { nil }
        }.first)
        let turn = try Self.turn(of: message, in: model)
        let reply = model.items(of: turn).compactMap { if case let .assistant(_, text) = $0 { text } else { nil } }
        return Sent(text: message.text, kinds: Dictionary(message.attachments.map { ($0.kind, 1) }, uniquingKeysWith: +),
                    reply: reply)
    }

    @Test func imageMessageLiveEqualsHistory() throws {
        let live = try Self.live("claude-user-attachments")
        let history = try Self.history("claude-history-image")
        for id in Self.attachmentMessages {
            let fromLive = try Self.sent(id, in: live)
            #expect(!fromLive.kinds.isEmpty && !fromLive.reply.isEmpty)
            #expect(try Self.sent(id, in: history) == fromLive, "\(id)")
        }
    }

    @Test func metaImageLineIsSkipped() throws {
        let entries = ClaudeHistoryReader.entries(from: try Self.fixture("claude-history-image", "jsonl"))
        #expect(entries == ClaudeHistoryReader.entries(from: try Self.fixture("claude-history-image", "jsonl")))
        let messages = entries.compactMap { if case let .userMessage(message) = $0 { message } else { nil } }
        #expect(!messages.contains { $0.text.contains("[Image: source:") })
        let first = try #require(messages.first)
        #expect(first.text == "What color is the square? One word.")
        let image = try #require(first.attachments.first)
        #expect(first.attachments.count == 1)
        #expect(image.kind == .image && image.name == "Image 1" && image.mediaType == "image/png")
        #expect(image.fileURL == nil)
        #expect(image.data?.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true)

        let documents = messages.flatMap(\.attachments).filter { $0.kind == .document }
        #expect(documents.map(\.name) == ["Document 1", "Document 1"])
        #expect(documents.map(\.mediaType) == ["application/pdf", "text/plain"])
        #expect(documents.first?.data?.starts(with: Array("%PDF".utf8)) == true)
        #expect(documents.last?.data == Data("The secret word is KIWI.".utf8))
    }

    private static func messages(_ data: Data) -> [UserMessage] {
        ClaudeHistoryReader.entries(from: data)
            .compactMap { if case let .userMessage(message) = $0 { message } else { nil } }
    }

    private static func title(_ data: Data) throws -> String {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-title-\(UUID()).jsonl")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return ClaudeHistoryReader.title(of: file).text
    }

    private static func userLine(_ uuid: String, _ content: Any) -> [String: Any] {
        ["type": "user", "uuid": uuid, "timestamp": "2026-12-20T03:00:00.000Z",
         "message": ["role": "user", "content": content]]
    }

    private static func attachmentLine(_ path: String) -> [String: Any] {
        ["type": "attachment", "attachment": [
            "type": "file", "filename": path, "displayPath": URL(fileURLWithPath: path).lastPathComponent,
            "content": ["type": "text", "file": ["filePath": path, "content": "x\n", "numLines": 1, "startLine": 1,
                                                 "totalLines": 1]],
        ]]
    }

    @Test func fileMentionBecomesChip() throws {
        let model = try Self.history("claude-history-image")
        let path = "/Users/me/Documents/Claude/Shuttle/.superpowers/spikes/runs/p4-image/note.txt"
        let inline = try #require(Self.message("@\(path) What is the secret word in that file? One word.", in: model))
        #expect(inline.attachments.isEmpty)
        let plain = try #require(Self.message(
            "Look at /Users/me/Documents/Claude/Shuttle/.superpowers/spikes/runs/p4-image/blue.png and tell me what "
                + "color the square is. One word.", in: model))
        #expect(plain.attachments.isEmpty)

        let data = try Self.lines([
            Self.userLine("0a8f2a4e-1111-4222-8333-444455556666", "Read this\n@/abs/./notes/a.txt"),
            Self.attachmentLine("/abs/notes/a.txt"),
            Self.userLine("1b8f2a4e-1111-4222-8333-444455556666", "Keep @/abs/b.txt as I typed it"),
            Self.attachmentLine("/abs/b.txt"),
        ])
        let messages = Self.messages(data)
        #expect(messages.map(\.text) == ["Read this", "Keep @/abs/b.txt as I typed it"])
        #expect(messages.map(\.attachments.count) == [1, 0])
        let chip = try #require(messages.first?.attachments.first)
        #expect(chip.kind == .file && chip.name == "a.txt" && chip.data == nil)
        #expect(chip.fileURL == URL(fileURLWithPath: "/abs/notes/a.txt"))
    }

    @Test func quotedMentionAfterAnImageBecomesChip() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
        let data = try Self.lines([
            Self.userLine("0a8f2a4e-1111-4222-8333-444455556666", [
                ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png]],
                ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "not base64!"]],
                ["type": "text", "text": "Compare these\nline two\n@\"/abs/d e.txt\"\n@\"/abs/plain.txt\""],
            ]),
            Self.attachmentLine("/abs/plain.txt"),
            Self.attachmentLine("/abs/unmentioned.txt"),
            Self.attachmentLine("/abs/d e.txt"),
            ["type": "attachment", "attachment": ["type": "directory", "path": "/abs"]],
            ["type": "assistant", "uuid": "7c1d0f6e-1111-4222-8333-444455556666",
             "timestamp": "2026-12-20T03:00:01.000Z",
             "message": ["id": "m1", "role": "assistant", "content": [["type": "text", "text": "Both."]]]],
            Self.attachmentLine("/abs/late.txt"),
        ])
        let messages = Self.messages(data)
        let message = try #require(messages.first)
        #expect(messages.count == 1)
        #expect(message.text == "Compare these\nline two")
        #expect(message.attachments.map(\.kind) == [.image, .image, .file, .file])
        #expect(message.attachments.map(\.name) == ["Image 1", "Image 2", "plain.txt", "d e.txt"])
        try #require(message.attachments.count == 4)
        #expect(message.attachments[0].data == Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(message.attachments[1].data == nil)
        #expect(message.attachments[3].fileURL?.path == "/abs/d e.txt")
    }

    @Test func filesOnlyMessageHasEmptyTextAndNoMentionTitle() throws {
        let data = try Self.lines([
            Self.userLine("0a8f2a4e-1111-4222-8333-444455556666", [["type": "text", "text": "@\"/abs/only.txt\""]]),
            Self.attachmentLine("/abs/only.txt"),
            Self.userLine("1b8f2a4e-1111-4222-8333-444455556666", "Second\n@\"/abs/two.txt\""),
            Self.attachmentLine("/abs/two.txt"),
        ])
        let messages = Self.messages(data)
        #expect(messages.map(\.text) == ["", "Second"])
        #expect(messages.map { $0.attachments.map(\.name) } == [["only.txt"], ["two.txt"]])
        #expect(try Self.title(data) == "Second")
    }

    @Test func sentFileMentionRoundTripsThroughHistory() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-mention-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("round trip.txt")
        try Data("The secret word is FIG.\n".utf8).write(to: file)

        let typed = "What is the secret word?\nOne word."
        let input = UserInput(text: typed, attachments: [
            ShuttleCore.Attachment(kind: .file, name: "round trip.txt", mediaType: nil, fileURL: file, data: nil),
        ])
        let sent = try #require(try JSONSerialization.jsonObject(with: try ClaudeUserLine.line(for: input))
            as? [String: Any])
        let content = try #require((sent["message"] as? [String: Any])?["content"])
        let data = try Self.lines([
            Self.userLine(input.id.uuidString.lowercased(), content),
            Self.attachmentLine(file.standardizedFileURL.path),
        ])
        let message = try #require(Self.messages(data).first)
        #expect(message.id == input.id)
        #expect(message.text == typed)
        #expect(message.attachments.map(\.kind) == [.file])
        #expect(message.attachments.first?.name == "round trip.txt")
        #expect(message.attachments.first?.fileURL?.standardizedFileURL.path == file.standardizedFileURL.path)
        #expect(try Self.title(data) == "What is the secret word?")
    }

    @Test func userMessagesCarryTheirTimestamp() throws {
        func line(_ uuid: String, _ content: String, at timestamp: String?) -> [String: Any] {
            var line = Self.userLine(uuid, content)
            line["timestamp"] = timestamp
            return line
        }
        let data = try Self.lines([
            line("0a8f2a4e-1111-4222-8333-444455556666", "Plain", at: "2026-12-20T03:00:00.250Z"),
            line("1b8f2a4e-1111-4222-8333-444455556666", "Read this\n@/abs/a.txt", at: "2026-12-20T03:01:00.000Z"),
            Self.attachmentLine("/abs/a.txt"),
            line("2c8f2a4e-1111-4222-8333-444455556666", "<command-name>/echo</command-name>",
                 at: "2026-12-20T03:02:00.000Z"),
            ["type": "system", "subtype": "local_command", "uuid": "3d8f2a4e-1111-4222-8333-444455556666",
             "timestamp": "2026-12-20T03:03:00.000Z", "content": "/help"],
            line("4e8f2a4e-1111-4222-8333-444455556666", "No time", at: nil),
        ])
        let messages = Self.messages(data)
        #expect(messages.map(\.text) == ["Plain", "Read this", "/echo", "/help", "No time"])
        #expect(messages.map(\.attachments.count) == [0, 1, 0, 0, 0])
        let start = 1_797_735_600_000
        #expect(messages.map { $0.sentAt.map { Int(($0.timeIntervalSince1970 * 1_000).rounded()) } }
            == [start + 250, start + 60_000, start + 120_000, start + 180_000, nil])
    }

    @Test func imageWithoutTextIsAMessage() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
        let data = try Self.lines([
            ["type": "user", "uuid": "0a8f2a4e-1111-4222-8333-444455556666",
             "message": ["role": "user", "content": [
                 ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png]],
             ]]],
            ["type": "user", "uuid": "1b8f2a4e-1111-4222-8333-444455556666",
             "message": ["role": "user", "content": "Second"]],
        ])
        let messages = Self.messages(data)
        #expect(messages.map(\.text) == ["", "Second"])
        #expect(messages.first?.attachments.map(\.kind) == [.image])
        #expect(try Self.title(data) == "Second")
    }

    // MARK: - Model

    private static func assistantLine(_ model: String, text: String, sidechain: Bool = false) -> [String: Any] {
        ["type": "assistant", "uuid": UUID().uuidString.lowercased(), "isSidechain": sidechain,
         "message": ["id": "msg-" + text, "role": "assistant", "model": model,
                     "content": [["type": "text", "text": text]]]]
    }

    @Test func historyReportsTheModelItLastRan() throws {
        let data = try Self.lines([
            ["type": "user", "uuid": "0a8f2a4e-1111-4222-8333-444455556666",
             "message": ["role": "user", "content": "Hello"]],
            Self.assistantLine("claude-opus-5-5", text: "one"),
            Self.assistantLine("claude-haiku-5-5", text: "two"),
            Self.assistantLine("claude-sonnet-5-5", text: "sub", sidechain: true),
            Self.assistantLine("<synthetic>", text: "three"),
        ])
        let entries = ClaudeHistoryReader.entries(from: data)
        #expect(entries.last == .event(.modelChanged("claude-haiku-5-5")))
        let model = Self.loaded(entries)
        let catalog = EngineCatalog(current: [ModelOption(id: "haiku", displayName: "Haiku 5.5", summary: nil,
                                                          resolvedID: "claude-haiku-5-5", effortLevels: [],
                                                          supportsFast: false, isRecommended: false)],
                                    more: [], commands: [])
        #expect(catalog.model(matching: model.model)?.id == "haiku")
    }

    @Test func historyWithoutARepliedModelReportsNone() throws {
        let data = try Self.lines([
            ["type": "user", "uuid": "0a8f2a4e-1111-4222-8333-444455556666",
             "message": ["role": "user", "content": "Hello"]],
        ])
        let entries = ClaudeHistoryReader.entries(from: data)
        #expect(!entries.contains { if case .event(.modelChanged) = $0 { true } else { false } })
    }
}
