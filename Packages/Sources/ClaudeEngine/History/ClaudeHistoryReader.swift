// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcCore/CLISession/CLISessionStore.swift, Apache License 2.0. Changed: logic only (400-line title sniff, envelope prefixes), rewritten to read HistoryEntry values.

import Foundation
import ShuttleCore
import Synchronization

// See docs/notes/implementation-notes.md#reading-the-clis-session-history
struct ClaudeHistoryReader {
    static let untitled = "New session"
    private static let titleLength = 80
    private static let headLines = 400
    private static let tailBytes = 64 * 1024
    /// Longer lines hold tool output or images, never a title.
    private static let longestTitleLine = 16 * 1024
    private static let listings = StampedCache<FileStamp, Listing>()

    struct Title: Sendable {
        let text: String
        /// From a title line, not the first message.
        let isGiven: Bool
    }

    private struct Listing: Sendable {
        let title: Title
        let lastMessageAt: Date?
    }

    /// A transcript is a subagent's file: its lines are all sidechain, and it has no compaction, chips or checklist.
    private enum Mode { case session, transcript }

    private static let mainAgentName = "the main conversation"

    private let mode: Mode
    private var mapper: ClaudeEventMapper
    /// Who started this session, for a brief that doesn't say.
    private let startedBy: (id: String, title: String)?
    private var checklist: ClaudeChecklistReplay?
    /// As the checklist tool left it.
    private var toolChecklist: Checklist?
    private var entries: [HistoryEntry] = []
    private var openTurn: OpenTurn?
    /// The calls that handed back a report, which show as replies.
    private var reports: Set<String> = []
    /// Ids of messages whose usage has been counted, in any turn.
    private var countedMessages: Set<String> = []
    private var compactionHeld = false
    private var localOutputs = 0
    /// The model of the last assistant line, which the session ran when it was left.
    private var lastModel: String?
    private var lastPlace: String?
    private let folder: URL?
    private var worktrees: [String: URL?] = [:]
    private var moves: [URL?] = [nil]
    /// The entry of a user message that is still its turn's last row, which an `attachment` line adds to.
    private var chipTarget: Int?
    private var rewound: Set<String> = []
    private let decoder = JSONDecoder()

    private init(mode: Mode, folder: URL? = nil, replaysChecklist: Bool, startedBy: (id: String, title: String)? = nil,
                 localSession: @escaping ClaudePeers.LocalLookup = { _ in nil }) {
        self.mode = mode
        self.folder = folder
        self.startedBy = startedBy
        mapper = ClaudeEventMapper(localSession: localSession)
        checklist = replaysChecklist ? ClaudeChecklistReplay() : nil
    }

    /// `storedChecklist`, the CLI's own copy, wins over the list the history's calls of the CLI's tools rebuild. The
    /// checklist tool's list wins over both, unless they changed later.
    /// `localSession` finds a session the desktop app names by its own id.
    static func entries(from data: Data, folder: URL? = nil, storedChecklist: Checklist? = nil,
                        startedBy: (id: String, title: String)? = nil,
                        localSession: @escaping ClaudePeers.LocalLookup = { _ in nil }) -> [HistoryEntry] {
        var reader = ClaudeHistoryReader(mode: .session, folder: folder, replaysChecklist: storedChecklist == nil,
                                         startedBy: startedBy, localSession: localSession)
        reader.readAll(data)
        if let model = reader.lastModel { reader.entries.append(.event(.modelChanged(model))) }
        if let checklist = later(reader.toolChecklist, than: storedChecklist ?? reader.checklist?.checklist) {
            reader.entries.append(.event(.checklist(checklist)))
        }
        // First, so that the changes made there count.
        return reader.moves.dropFirst().map { .event(.worktreeChanged($0)) } + reader.entries
    }

    private static func later(_ checklist: Checklist?, than other: Checklist?) -> Checklist? {
        guard let checklist, let other else { return checklist ?? other }
        return (checklist.updatedAt ?? .distantPast) >= (other.updatedAt ?? .distantPast) ? checklist : other
    }

    private mutating func noteChecklist(in events: [EngineEvent], at timestamp: Date?) {
        for case .checklist(let list) in events {
            toolChecklist = Checklist(items: list.items, updatedAt: timestamp ?? toolChecklist?.updatedAt)
        }
    }

    /// A subagent's transcript as a thread; its first user line is the subagent's prompt.
    static func transcriptEntries(from data: Data) -> [HistoryEntry] {
        var reader = ClaudeHistoryReader(mode: .transcript, replaysChecklist: false)
        reader.readAll(data)
        if let model = reader.lastModel { reader.entries.append(.event(.modelChanged(model))) }
        return reader.entries
    }

    private mutating func readAll(_ data: Data) {
        if mode == .session { rewound = ClaudeRewinds.removed(in: data) }
        JSONLines.forEachLine(in: data) { read($0) }
        releaseCompaction()
        closeTurn()
    }

    /// Newest first; a session found in several directories is listed once, from its newest file.
    static func sessions(from files: [ClaudeProjectDirectory.SessionFile], folder: URL) -> [SessionSummary] {
        let newest = Array(Dictionary(files.map { ($0.id, $0) }) { $0.modified >= $1.modified ? $0 : $1 }.values)
        // Side by side, so the sidebar doesn't wait for hundreds of files read in turn.
        let summaries = Mutex<[SessionSummary]>([])
        DispatchQueue.concurrentPerform(iterations: newest.count) { index in
            let file = newest[index]
            let listing = listings.value(for: file.url.path, stamp: file.stamp) {
                let listing = autoreleasepool {
                    Listing(title: title(of: file.url), lastMessageAt: lastMessageDate(of: file.url))
                }
                return (listing, keep: true)
            }
            let summary = SessionSummary(id: file.id, engine: .claude, folder: folder, title: listing.title.text,
                                         updatedAt: listing.lastMessageAt ?? file.modified,
                                         hasTitle: listing.title.isGiven)
            summaries.withLock { $0.append(summary) }
        }
        return summaries.withLock { $0 }
        .sorted { $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id }
    }

    // See docs/notes/implementation-notes.md#reading-the-clis-session-history
    private static func lastMessageDate(of file: URL) -> Date? {
        let decoder = JSONDecoder()
        var lastMessage: Date?
        var lastCommand: Date?
        JSONLines.forEachLineFromTheEnd(of: file) { line in
            guard datingTypes.contains(where: { $0.isIn(line) }),
                  let head = try? decoder.decode(HistoryLine.self, from: line),
                  let timestamp = head.timestamp else { return true }
            if isConversation(head) {
                lastMessage = timestamp
                return false
            }
            if lastCommand == nil, isCommand(head) { lastCommand = timestamp }
            return true
        }
        return lastMessage ?? lastCommand
    }

    private static let datingTypes = [#""user""#, #""assistant""#, #""local_command""#].map(BytePattern.init)
    private static let titleKey = BytePattern("-title")
    private static let userKey = BytePattern(#""user""#)

    private static func isCommand(_ line: HistoryLine) -> Bool {
        if case .message(_, isCommand: true) = classify(line).kind { return true }
        return line.subtype == "local_command" && line.systemContent?.drop { $0.isWhitespace }.hasPrefix("/") == true
    }

    private static func isConversation(_ line: HistoryLine) -> Bool {
        if line.type == "assistant" { return !line.isSidechain && !line.isSyntheticAssistant }
        return switch classify(line).kind {
        case .message(_, let isCommand): !isCommand
        case .agentTurn, .brief, .toolResults, .interruption: true
        case .commandOutput, .skipped: false
        }
    }

    static func title(of file: URL) -> Title {
        var customTitle: String?
        var aiTitle: String?
        let decoder = JSONDecoder()
        func visit(_ line: Data) {
            if line.count <= longestTitleLine, titleKey.isIn(line),
               let titled = try? decoder.decode(TitleLine.self, from: line) {
                switch titled.type {
                case "custom-title": customTitle = titled.customTitle ?? customTitle
                case "ai-title": aiTitle = titled.aiTitle ?? aiTitle
                default: break
                }
            }
        }
        JSONLines.forEachLine(of: file, limit: headLines) { visit($0); return true }
        JSONLines.wholeLines(inLast: tailBytes, of: file).forEach(visit)
        if let given = customTitle ?? aiTitle { return Title(text: given, isGiven: true) }
        return Title(text: firstMessage(of: file) ?? untitled, isGiven: false)
    }

    private static func firstMessage(of file: URL) -> String? {
        var first: (id: String?, text: String)?
        var rewinds = ClaudeRewinds()
        let decoder = JSONDecoder()
        JSONLines.forEachLine(of: file, limit: headLines) { line in
            rewinds.read(line)
            if let id = first?.id, rewinds.hasRemoved(id) { first = nil }
            guard first == nil, userKey.isIn(line), let head = try? decoder.decode(HistoryLine.self, from: line),
                  let text = titleText(classify(head).kind).map({ oneLine(withoutMentions($0)) }), !text.isEmpty
            else { return true }
            first = (head.uuid, text)
            return true
        }
        return first?.text
    }

    /// A brief of Shuttle's own counts: the session has no message before it.
    private static func titleText(_ kind: UserLine.Kind) -> String? {
        switch kind {
        case .message(let text, _), .brief(let text, from: .some): text
        default: nil
        }
    }

    // MARK: - Lines

    private mutating func read(_ data: Data) {
        guard let head = try? decoder.decode(HistoryLine.self, from: data) else { return }
        if mode == .transcript, let text = head.mainAgentMessage { return mainAgentSaid(text, kind: .received, in: head) }
        guard !head.isMeta || head.isPeerMessage, mode == .transcript || !head.isSidechain else { return }
        if let id = head.uuid, rewound.contains(id) { return }
        guard mode == .session || head.type == "user" || head.type == "assistant" else { return }
        if let place = head.place, place != lastPlace { note(place) }
        switch head.type {
        case "user":
            let line = Self.classify(head, acceptsSidechain: mode == .transcript)
            let news = mapper.sessionLines(in: line.reminders, id: head.uuid, at: head.timestamp)
            switch line.kind {
            case .message(let text, _) where mode == .transcript && entries.isEmpty && head.media.isEmpty:
                mainAgentSaid(text, kind: .brief, in: head)
            case .message(let text, let isCommand):
                let id = head.uuid.flatMap(UUID.init(uuidString:)) ?? UUID()
                closeTurn(before: news)
                startUserTurn(UserMessage(id: id, text: text, attachments: Self.attachments(head.media, of: id),
                                          isCommand: isCommand, sentAt: head.timestamp), at: head.timestamp)
            case .agentTurn:
                closeTurn(before: news + (head.peer.map {
                    mapper.received($0, text: head.userText ?? "", id: head.uuid, at: head.timestamp)
                } ?? []))
                startTurn(.agent, at: head.timestamp)
                if !news.isEmpty, head.peer == nil { noteOpeningMessage(head.uuid) }
                releaseCompaction()
            case .brief(let text, let parent):
                let parent = parent ?? startedBy
                closeTurn(before: news + [SessionLine(id: (head.uuid ?? UUID().uuidString).lowercased(), kind: .brief,
                                                      name: parent?.title ?? ClaudePeers.unknownName,
                                                      sessionID: parent?.id, text: text, at: head.timestamp)])
                startTurn(.agent, at: head.timestamp)
                noteOpeningMessage(head.uuid)
                releaseCompaction()
            case .toolResults:
                mapThroughMapper(data, at: head.timestamp)
                openTurn?.hasReply = false
                checklist?.noteResult(in: data, at: head.timestamp)
                note(head.timestamp)
            case .interruption:
                add(news)
                openTurn?.interrupted = true
                note(head.timestamp)
            case .commandOutput:
                add(news)
                note(head.timestamp)
            case .skipped:
                add(news)
            }
        case "assistant":
            if let model = head.assistantModel { lastModel = model }
            let known = reports.count
            mapThroughMapper(data, at: head.timestamp)
            if !head.isSyntheticAssistant { count(head.assistantUsage, of: head.assistantMessageID) }
            openTurn?.hasReply = head.endsReply
            checklist?.noteCalls(in: data)
            note(head.timestamp)
            // What it says after its report would hide it in Answers only.
            if reports.count > known { closeTurn() }
        case "system" where head.subtype == "compact_boundary":
            compactionHeld = true
        case "system" where head.subtype == "local_command":
            guard let content = head.systemContent else { return }
            let command = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if command.hasPrefix("/") {
                let id = head.uuid.flatMap(UUID.init(uuidString:)) ?? UUID()
                startUserTurn(UserMessage(id: id, text: command, isCommand: true, sentAt: head.timestamp),
                              at: head.timestamp)
                return
            }
            guard let output = Self.inner("local-command-stdout", of: content).map(LocalCommandText.stripped),
                  !output.isEmpty else { return }
            if openTurn == nil { startTurn(.agent, at: head.timestamp) }
            releaseCompaction()
            localOutputs += 1
            entries.append(.event(.commandOutput(id: head.uuid ?? "local-command-\(localOutputs)", text: output)))
            chipTarget = nil
            note(head.timestamp)
        case "attachment" where head.midTurnMessage != nil:
            guard let sent = head.midTurnMessage else { return }
            let (reminders, text) = ClaudeReminders.split(sent.text)
            let news = sent.peer.map { mapper.received($0, text: text, id: sent.id ?? head.uuid, at: head.timestamp) }
                ?? mapper.sessionLines(in: reminders, id: sent.id ?? head.uuid, at: head.timestamp)
            add(news)
            guard sent.peer == nil, !text.allSatisfy(\.isWhitespace) || !sent.media.isEmpty,
                  !ClaudeReminders.isFollowUp(text) else { return }
            let id = sent.id.flatMap(UUID.init(uuidString:)) ?? UUID()
            chipTarget = entries.count
            entries.append(.userMessage(UserMessage(id: id, text: text,
                                                    attachments: Self.attachments(sent.media, of: id),
                                                    sentAt: head.timestamp)))
        case "attachment":
            guard let path = head.attachedFile, let index = chipTarget,
                  case .userMessage(let message) = entries[index],
                  let text = Self.removingMention(of: path, from: message.text) else { return }
            let file = URL(fileURLWithPath: path)
            let chip = Attachment(id: Self.attachmentID(message.id, message.attachments.count), kind: .file,
                                  name: file.lastPathComponent, mediaType: nil, fileURL: file, data: nil)
            entries[index] = .userMessage(UserMessage(id: message.id, text: text,
                                                      attachments: message.attachments + [chip],
                                                      isCommand: message.isCommand, sentAt: message.sentAt))
        default:
            break
        }
    }

    private mutating func note(_ place: String) {
        lastPlace = place
        guard let folder else { return }
        let worktree = worktrees[place] ?? GitCheckout.worktree(at: URL(fileURLWithPath: place), for: folder)
        worktrees[place] = .some(worktree)
        if worktree != moves.last { moves.append(worktree) }
    }

    /// Only thread rows are kept: turns are the reader's, since history has no `result` lines.
    private mutating func mapThroughMapper(_ line: Data, at timestamp: Date?) {
        let mapped = mapper.map(line: line)
        noteChecklist(in: mapped, at: timestamp)
        let events = mapped.compactMap { event -> EngineEvent? in
            switch event {
            case .toolCall(let call): report(in: call) ?? event
            case .toolResult(let result): reports.contains(result.toolCallID) ? nil : event
            case .assistantText, .thinking, .sessionLine, .permissionDenied: event
            default: nil
            }
        }
        guard !events.isEmpty else { return }
        if openTurn == nil { startTurn(.agent, at: timestamp) }
        releaseCompaction()
        entries += events.map(HistoryEntry.event)
        chipTarget = nil
    }

    private mutating func report(in call: ToolCall) -> EngineEvent? {
        guard mode == .transcript, call.name == ClaudeTools.handbackTool, let text = call.input,
              !text.allSatisfy(\.isWhitespace) else { return nil }
        reports.insert(call.id)
        return .assistantText(messageID: call.id, text: text)
    }

    private mutating func mainAgentSaid(_ text: String, kind: SessionLine.Kind, in line: HistoryLine) {
        closeTurn(before: [SessionLine(id: (line.uuid ?? UUID().uuidString).lowercased(), kind: kind,
                                       name: Self.mainAgentName, text: text, at: line.timestamp)])
        startTurn(.agent, at: line.timestamp)
    }

    private mutating func add(_ lines: [SessionLine]) {
        guard !lines.isEmpty else { return }
        entries += lines.map { .event(.sessionLine($0)) }
        chipTarget = nil
    }

    // MARK: - Attachments

    private static func attachments(_ media: [HistoryLine.Media], of message: UUID) -> [Attachment] {
        var counts: [Attachment.Kind: Int] = [:]
        return media.enumerated().map { index, item in
            counts[item.kind, default: 0] += 1
            let name = (item.kind == .image ? "Image " : "Document ") + String(counts[item.kind, default: 0])
            return Attachment(id: attachmentID(message, index), kind: item.kind, name: name,
                              mediaType: item.mediaType, fileURL: nil,
                              data: item.isBase64 ? Data(base64Encoded: item.data) : Data(item.data.utf8))
        }
    }

    // See docs/notes/implementation-notes.md#reading-the-clis-session-history
    private static func removingMention(of path: String, from text: String) -> String? {
        let target = URL(fileURLWithPath: path).standardizedFileURL.path
        var lines = text.components(separatedBy: "\n")
        for index in lines.indices.reversed() {
            guard let mentioned = mentionedPath(lines[index]) else { return nil }
            if mentioned == target {
                lines.remove(at: index)
                return lines.joined(separator: "\n")
            }
        }
        return nil
    }

    private static func withoutMentions(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        while let last = lines.last, mentionedPath(last) != nil { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// The standardized path of a line that is only `@"<absolute path>"` or `@<absolute path>`.
    private static func mentionedPath(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("@") else { return nil }
        var path = trimmed.dropFirst()
        if path.count > 1, path.hasPrefix("\""), path.hasSuffix("\"") {
            path = path.dropFirst().dropLast()
        } else if path.contains(where: \.isWhitespace) {
            return nil
        }
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: String(path)).standardizedFileURL.path
    }

    /// The message's id with its last bytes stepped by the attachment's position, so a reload gives the same ids.
    private static func attachmentID(_ message: UUID, _ index: Int) -> UUID {
        var bytes = message.uuid
        bytes.15 &+= UInt8(truncatingIfNeeded: index + 1)
        bytes.14 &+= UInt8(truncatingIfNeeded: (index + 1) >> 8)
        return UUID(uuid: bytes)
    }

    // MARK: - Turns

    private struct OpenTurn {
        var first: Date?
        var last: Date?
        var interrupted = false
        /// Whether its last line ends a reply; not so when the app quit in the middle or an error came instead.
        var hasReply = false
        var input = 0, output = 0, cacheCreation = 0, cacheRead = 0
        var unreadMessages: Set<String> = []
        var hasUnreadLine = false

        var tokensKnown: Bool { unreadMessages.isEmpty && !hasUnreadLine }
    }

    private mutating func startTurn(_ origin: TurnOrigin, at timestamp: Date?) {
        closeTurn()
        entries.append(.event(.turnStarted(origin)))
        openTurn = OpenTurn(first: timestamp, last: timestamp)
        chipTarget = nil
    }

    private mutating func noteOpeningMessage(_ uuid: String?) {
        guard let id = uuid.flatMap(UUID.init(uuidString:)) else { return }
        entries.append(.event(.userMessage(id: id, delivery: .startedForAgent)))
    }

    private mutating func startUserTurn(_ message: UserMessage, at timestamp: Date?) {
        startTurn(.user, at: timestamp)
        chipTarget = entries.count
        entries += [.userMessage(message), .event(.userMessage(id: message.id, delivery: .started))]
        releaseCompaction()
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

    // See docs/notes/implementation-notes.md#stats-from-history
    private mutating func count(_ usage: WireUsage?, of messageID: String?) {
        guard var turn = openTurn else { return }
        if let messageID, countedMessages.contains(messageID) { return }
        if let usage, let input = usage.input_tokens, let output = usage.output_tokens {
            turn.input += input
            turn.output += output
            turn.cacheCreation += usage.cache_creation_input_tokens ?? 0
            turn.cacheRead += usage.cache_read_input_tokens ?? 0
            if let messageID {
                countedMessages.insert(messageID)
                turn.unreadMessages.remove(messageID)
            }
        } else if let messageID {
            turn.unreadMessages.insert(messageID)
        } else {
            turn.hasUnreadLine = true
        }
        openTurn = turn
    }

    /// A line that begins a turn stands before it, not in the turn that is over.
    private mutating func closeTurn(before lines: [SessionLine]) {
        closeTurn()
        add(lines)
    }

    /// Lines are not always in time order, so a duration is never negative.
    private mutating func closeTurn() {
        guard let turn = openTurn else { return }
        noteChecklist(in: mapper.endChecklistTurn(well: turn.hasReply && !turn.interrupted), at: turn.last)
        var durationMs = 0
        if let first = turn.first, let last = turn.last {
            durationMs = max(0, Int((last.timeIntervalSince(first) * 1000).rounded()))
        }
        entries.append(.event(.turnFinished(TurnUsage(inputTokens: turn.input, outputTokens: turn.output,
                                                      cacheCreationTokens: turn.cacheCreation,
                                                      cacheReadTokens: turn.cacheRead, durationMs: durationMs,
                                                      outcome: turn.interrupted ? .interrupted : .completed,
                                                      tokensKnown: turn.tokensKnown))))
        openTurn = nil
    }

    /// Whether a line beside an older one was sent after a rewind. Tool results share a parent without one.
    static func startsBranch(_ data: Data) -> Bool {
        guard let line = try? JSONDecoder().decode(HistoryLine.self, from: data) else { return false }
        guard line.type == "user" else { return line.type == "system" && line.subtype == "local_command" }
        guard !line.isCompactSummary, !line.hasToolResult else { return false }
        if case .interruption = classify(line).kind { return false }
        return true
    }

    static func isReply(_ data: Data) -> Bool {
        guard let line = try? JSONDecoder().decode(HistoryLine.self, from: data) else { return false }
        return line.type == "assistant" && !line.isSyntheticAssistant
    }

    // MARK: - User lines

    private struct UserLine {
        enum Kind {
            case message(String, isCommand: Bool)
            case agentTurn
            /// What another session told this one to do; `from` is nil when the line doesn't say who.
            case brief(String, from: (id: String, title: String)?)
            case toolResults
            case interruption
            /// Stdout or stderr in a user line (`/compact`'s): not shown, as live skips its replay, but it ends the turn.
            case commandOutput
            case skipped
        }

        let kind: Kind
        var reminders: [String] = []
    }

    private static let skippedPrefixes = ["<local-command-", "<artifact-"]

    private static func classify(_ line: HistoryLine, acceptsSidechain: Bool = false) -> UserLine {
        guard line.type == "user", acceptsSidechain || !line.isSidechain, !line.isCompactSummary
        else { return UserLine(kind: .skipped) }
        if line.isPeerMessage { return UserLine(kind: .agentTurn) }
        guard !line.isMeta else { return UserLine(kind: .skipped) }
        if line.hasToolResult { return UserLine(kind: .toolResults) }
        guard let written = line.userText ?? (line.media.isEmpty ? nil : "") else { return UserLine(kind: .skipped) }
        let (reminders, text) = ClaudeReminders.split(written)
        return UserLine(kind: kind(of: text, behind: reminders, in: line), reminders: reminders)
    }

    private static func kind(of text: String, behind reminders: [String], in line: HistoryLine) -> UserLine.Kind {
        if let parent = reminders.lazy.compactMap(SessionEnvelope.parent).first {
            return .brief(text, from: (parent.sessionID, parent.title))
        }
        let start = text.drop { $0.isWhitespace }
        if let brief = ClaudeReminders.brief(in: text) { return .brief(brief, from: nil) }
        if line.isFromHost || ClaudeReminders.isFollowUp(text) { return .agentTurn }
        if start.isEmpty {
            if !line.media.isEmpty { return .message(text, isCommand: false) }
            return reminders.contains(where: ClaudeReminders.isAboutSessions) ? .agentTurn : .skipped
        }
        if start.hasPrefix("<task-notification>") { return .agentTurn }
        if start.hasPrefix("[Request interrupted by user") { return .interruption }
        if start.hasPrefix("<command-name>") || start.hasPrefix("<command-message>") {
            return command(text).map { .message($0, isCommand: true) } ?? .skipped
        }
        if start.hasPrefix("<local-command-stdout>") || start.hasPrefix("<local-command-stderr>") {
            return .commandOutput
        }
        if skippedPrefixes.contains(where: { start.hasPrefix($0) }) { return .skipped }
        return .message(text, isCommand: false)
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
    /// The folder the agent was in.
    let place: String?
    let isSidechain: Bool
    let isMeta: Bool
    let isCompactSummary: Bool
    /// A main-thread message from another session (a subagent's handback), which the CLI answers in its own turn.
    let isPeerMessage: Bool
    let peer: PeerOrigin?
    /// Written by the app that runs the CLI, never by the user.
    let isFromHost: Bool
    let userText: String?
    /// What the agent that started a subagent wrote to it later, without the words the CLI puts around it.
    let mainAgentMessage: String?
    let media: [Media]
    let hasToolResult: Bool
    let systemContent: String?
    /// The path of an `attachment` line of type `file`.
    let attachedFile: String?
    /// A message sent while a turn ran, which the CLI saves only as an attachment of that turn.
    let midTurnMessage: MidTurnMessage?
    /// The model an `assistant` line reports, without the CLI's `<synthetic>` stand-in.
    let assistantModel: String?
    let assistantMessageID: String?
    let assistantUsage: WireUsage?
    /// The CLI's own stand-in reply (an API error, an empty answer), which no API call produced.
    let isSyntheticAssistant: Bool
    let endsReply: Bool

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        subtype = container.lenient(String.self, forKey: .subtype)
        uuid = container.lenient(String.self, forKey: .uuid)
        timestamp = container.lenient(String.self, forKey: .timestamp).flatMap(WireTimestamp.parse)
        place = container.lenient(String.self, forKey: .cwd)
        isSidechain = container.lenient(Bool.self, forKey: .isSidechain) ?? false
        isMeta = container.lenient(Bool.self, forKey: .isMeta) ?? false
        isCompactSummary = container.lenient(Bool.self, forKey: .isCompactSummary) ?? false
        let turnOrigin = type == "user" ? container.lenient(String.self, forKey: .turnOrigin) : nil
        isPeerMessage = !isSidechain && turnOrigin == "peer"
        peer = isPeerMessage ? container.lenient(PeerOrigin.self, forKey: .origin) : nil
        isFromHost = turnOrigin == "host_synthetic"
        systemContent = type == "system" ? container.lenient(String.self, forKey: .content) : nil
        let message = type == "user" ? container.lenient(Message.self, forKey: .message) : nil
        userText = message?.text
        let isMainAgents = isSidechain && isMeta && type == "user"
            && container.lenient(PeerOrigin.self, forKey: .origin)?.kind == "coordinator"
        mainAgentMessage = isMainAgents ? message?.text.map(Self.withoutFrame) : nil
        media = message?.media ?? []
        hasToolResult = message?.hasToolResult ?? false
        let attached = type == "attachment" ? container.lenient(Attached.self, forKey: .attachment) : nil
        attachedFile = attached?.type == "file" ? attached?.filename : nil
        midTurnMessage = attached?.midTurnMessage
        let assistant = type == "assistant" ? container.lenient(AssistantMessage.self, forKey: .message) : nil
        assistantModel = assistant?.model.flatMap { $0.isEmpty || $0 == "<synthetic>" ? nil : $0 }
        assistantMessageID = assistant?.id.flatMap { $0.isEmpty ? nil : $0 }
        assistantUsage = assistant?.usage
        isSyntheticAssistant = assistant?.model == "<synthetic>"
        endsReply = assistant?.stopReason == "end_turn"
    }
    enum CodingKeys: String, CodingKey {
        case type, subtype, uuid, timestamp, isSidechain, isMeta, isCompactSummary, turnOrigin, origin, content, message
        case attachment, cwd
    }

    private static func withoutFrame(_ text: String) -> String {
        var text = text[...]
        if text.hasPrefix("The coordinator sent a message"), let end = text.firstIndex(of: "\n") {
            text = text[text.index(after: end)...]
        }
        let closing = "Address this before completing your current task."
        if text.hasSuffix(closing) { text = text.dropLast(closing.count) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An image or document block; its data is decoded only when the reader builds the attachment.
    struct Media: Equatable {
        let kind: Attachment.Kind
        let mediaType: String?
        let isBase64: Bool
        let data: String
    }

    struct AssistantMessage: Decodable {
        let model: String?
        let id: String?
        let usage: WireUsage?
        let stopReason: String?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            model = container.lenient(String.self, forKey: .model)
            id = container.lenient(String.self, forKey: .id)
            usage = container.lenient(WireUsage.self, forKey: .usage)
            stopReason = container.lenient(String.self, forKey: .stopReason)
        }
        enum CodingKeys: String, CodingKey { case model, id, usage, stopReason = "stop_reason" }
    }

    struct Message: Decodable {
        let text: String?
        let media: [Media]
        let hasToolResult: Bool
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let string = container.lenient(String.self, forKey: .content) {
                text = string
                media = []
                hasToolResult = false
                return
            }
            let blocks = container.lossyArray(of: Block.self, forKey: .content)?.elements ?? []
            let texts = blocks.compactMap { $0.type == "text" ? $0.text : nil }
            text = texts.isEmpty ? nil : texts.joined(separator: "\n\n")
            media = blocks.compactMap(\.media)
            hasToolResult = blocks.contains { $0.type == "tool_result" }
        }
        enum CodingKeys: String, CodingKey { case content }
    }

    struct Block: Decodable {
        let type: String?
        let text: String?
        let media: Media?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = container.lenient(String.self, forKey: .type)
            text = container.lenient(String.self, forKey: .text)
            let kind: Attachment.Kind? = switch type {
            case "image": .image
            case "document": .document
            default: nil
            }
            media = kind.flatMap { kind in
                container.lenient(Source.self, forKey: .source).flatMap { source in
                    source.data.map { Media(kind: kind, mediaType: source.mediaType, isBase64: source.type != "text",
                                            data: $0) }
                }
            }
        }
        enum CodingKeys: String, CodingKey { case type, text, source }
    }

    struct Source: Decodable {
        let type: String?
        let mediaType: String?
        let data: String?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = container.lenient(String.self, forKey: .type)
            mediaType = container.lenient(String.self, forKey: .mediaType)
            data = container.lenient(String.self, forKey: .data)
        }
        enum CodingKeys: String, CodingKey {
            case type, data
            case mediaType = "media_type"
        }
    }

    struct MidTurnMessage {
        let id: String?
        let text: String
        let media: [Media]
        /// The session or subagent it is from; nil for the user's.
        let peer: PeerOrigin?
    }

    struct Attached: Decodable {
        let type: String?
        let filename: String?
        let midTurnMessage: MidTurnMessage?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = container.lenient(String.self, forKey: .type)
            filename = container.lenient(String.self, forKey: .filename)
            midTurnMessage = type == "queued_command" ? Self.midTurnMessage(container) : nil
        }

        /// Task notices and relays are saved the same way.
        private static func midTurnMessage(_ container: KeyedDecodingContainer<CodingKeys>) -> MidTurnMessage? {
            guard container.lenient(String.self, forKey: .commandMode) == "prompt" else { return nil }
            let origin = container.lenient(PeerOrigin.self, forKey: .origin)
            let peer = origin?.kind == "peer" ? origin : nil
            if peer == nil {
                guard container.lenient(Bool.self, forKey: .isMeta) != true,
                      !container.contains(.origin) || origin?.kind == "human" else { return nil }
            }
            let id = container.lenient(String.self, forKey: .source_uuid)
            if let text = container.lenient(String.self, forKey: .prompt) {
                return MidTurnMessage(id: id, text: text, media: [], peer: peer)
            }
            guard let blocks = container.lossyArray(of: Block.self, forKey: .prompt)?.elements, !blocks.isEmpty else {
                return nil
            }
            return MidTurnMessage(id: id, text: blocks.compactMap { $0.type == "text" ? $0.text : nil }
                                      .joined(separator: "\n\n"), media: blocks.compactMap(\.media), peer: peer)
        }

        enum CodingKeys: String, CodingKey { case type, filename, commandMode, isMeta, origin, source_uuid, prompt }
    }
}
