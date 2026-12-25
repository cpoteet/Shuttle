import Foundation
import ShuttleCore

/// Who wrote a user line that the user didn't.
struct PeerOrigin: Decodable {
    /// One of several messages the CLI joined in a line.
    struct Member: Decodable {
        let body: String?
        let msg_id: String?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            body = container.lenient(String.self, forKey: .body)
            msg_id = container.lenient(String.self, forKey: .msg_id)
        }
        enum CodingKeys: String, CodingKey { case body, msg_id }
    }

    let kind: String?
    let from: String?
    let name: String?
    let body: String?
    let msg_id: String?
    let verifiedPeerPid: Int?
    let members: [Member]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = container.lenient(String.self, forKey: .kind)
        from = container.lenient(String.self, forKey: .from)
        name = container.lenient(String.self, forKey: .name)
        body = container.lenient(String.self, forKey: .body)
        msg_id = container.lenient(String.self, forKey: .msg_id)
        verifiedPeerPid = container.lenient(Int.self, forKey: .verifiedPeerPid)
        members = container.lossyArray(of: Member.self, forKey: .members)?.elements ?? []
    }
    enum CodingKeys: String, CodingKey { case kind, from, name, body, msg_id, verifiedPeerPid, members }
}

/// What a thread has said about other sessions so far, and the lines that come of it.
// See docs/notes/implementation-notes.md#lines-about-other-sessions
struct ClaudePeers {
    /// The CLI's id and the title of a session that the desktop app names by its own id.
    typealias LocalLookup = @Sendable (String) -> (id: String, title: String)?

    static let unknownName = "another session"
    private static let messageTag = "<cross-session-message"
    private static let othersContent = "\n\n<artifact-content-authored-by-others/>"
    private static let startTools: Set<String> = ["mcp__shuttle__start_session", "mcp__ccd_session__start_session"]

    private let sessionsRoot: URL?
    private let localSession: LocalLookup
    private var titles: [String: String] = [:]
    private var proposals: [String: String] = [:]
    private var subagentNames: Set<String> = []

    /// `sessionsRoot` holds the CLI's records of running sessions; a process id says nothing about a saved message.
    init(sessionsRoot: URL?, localSession: @escaping LocalLookup) {
        self.sessionsRoot = sessionsRoot
        self.localSession = localSession
    }

    mutating func noteCall(name: String, input: JSONValue?) {
        if name == "Agent" || name == "Task", let agent = input?["name"]?.stringValue { subagentNames.insert(agent) }
    }

    // MARK: - Received

    /// Nothing for a subagent's report, which the CLI brings in the same way.
    mutating func received(_ origin: PeerOrigin, text: String, id: String, at date: Date?) -> [SessionLine] {
        guard let tagged = Self.sessionMessage(in: text) else { return [] }
        let title = name(origin.from, given: origin.name)
        if let from = origin.from { titles[from] = title }
        let sessionID = sessionID(origin.from, process: origin.verifiedPeerPid)
        func line(_ body: String, id: String) -> SessionLine {
            SessionLine(id: id, kind: .received, name: title, sessionID: sessionID, text: Self.words(body), at: date)
        }
        guard origin.members.isEmpty else {
            return origin.members.enumerated().compactMap { index, member in
                member.body.map { line($0, id: member.msg_id ?? "\(id)-\(index)") }
            }
        }
        return [line(origin.body ?? Self.inside(tagged), id: origin.msg_id ?? id)]
    }

    func held(_ hold: WirePeerHold) -> SessionLine {
        SessionLine(id: hold.hold_id ?? hold.message_uuid ?? UUID().uuidString, kind: .held,
                    name: name(hold.from, given: hold.from_name), sessionID: sessionID(hold.from, process: nil),
                    at: hold.timestamp ?? Date())
    }

    /// The text from the message's tag on; a report that only quotes the tag has its own in front.
    private static func sessionMessage(in text: String) -> Substring? {
        var start = text.drop { $0.isWhitespace }
        if !start.hasPrefix("<") { start = start.drop { !$0.isNewline }.drop { $0.isWhitespace } }
        return start.hasPrefix(messageTag) ? start : nil
    }

    private static func inside(_ tagged: Substring) -> String {
        guard let open = tagged.firstIndex(of: ">") else { return "" }
        let inner = tagged[tagged.index(after: open)...]
        let end = inner.range(of: "</cross-session-message>", options: .backwards)?.lowerBound ?? inner.endIndex
        return String(inner[..<end])
    }

    private static func words(_ body: String) -> String {
        body[..<(body.range(of: othersContent)?.lowerBound ?? body.endIndex)]
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Reminders

    mutating func lines(in reminders: [String], id: String, at date: Date?) -> [SessionLine] {
        var lines: [SessionLine] = []
        for reminder in reminders {
            lines += SessionEnvelope.lines(inReminder: reminder, messageID: id, at: date)
            guard let note = ClaudeReminders.note(in: reminder) else { continue }
            titles[note.address] = note.title
            var kind = SessionLine.Kind.failed
            var text = note.text
            switch note.kind {
            case .finished: kind = .finished
            case .failed: break
            case .started(let proposal):
                kind = .started
                text = proposals[proposal] ?? ""
            }
            lines.append(SessionLine(id: "\(id)-note-\(lines.count)", kind: kind, name: note.title,
                                     sessionID: note.sessionID ?? localSession(note.address)?.id, text: text, at: date))
        }
        return lines
    }

    // MARK: - Calls

    /// The line that stands in for a call; nil when the call keeps its row.
    mutating func line(forCall id: String, name: String, input: JSONValue?, result: WireToolResult,
                       at date: Date?) -> SessionLine? {
        guard let answer = ClaudeTools.resultText(result.content) else { return nil }
        if name == "SendMessage" { return sent(id, input: input, answer: answer, at: date) }
        if Self.startTools.contains(name), !result.isError { return started(id, input: input, answer: answer, at: date) }
        return nil
    }

    private mutating func sent(_ id: String, input: JSONValue?, answer: String, at date: Date?) -> SessionLine? {
        guard let to = input?["to"]?.stringValue ?? input?["recipient"]?.stringValue, !to.isEmpty,
              let text = input?["message"]?.stringValue ?? input?["content"]?.stringValue,
              let reply = try? JSONDecoder().decode(JSONValue.self, from: Data(answer.utf8)),
              let isDelivered = reply["success"]?.boolValue else { return nil }
        let says = reply["message"]?.stringValue ?? ""
        guard isSession(to, kind: input?["recipient_kind"]?.stringValue, reply: reply, isDelivered: isDelivered)
        else { return nil }
        if let title = Self.title(after: "session \(to) (\"", upTo: "\"): ", or: "\"); ", in: says) {
            titles[to] = title
        } else if titles[to] == nil, Self.isAddress(to) || UUID(uuidString: to) != nil,
                  let arrow = says.range(of: "→ ", options: .backwards),
                  let end = says[arrow.upperBound...].range(of: " (") {
            titles[to] = String(says[arrow.upperBound..<end.lowerBound])
        }
        let failure = says.split(whereSeparator: \.isNewline).first.map(String.init) ?? "It wasn’t delivered."
        return SessionLine(id: id, kind: .sent(failure: isDelivered ? nil : failure), name: self.name(to, given: nil),
                           sessionID: sessionID(to, process: nil), text: text, at: date, toolCallID: id)
    }

    private func isSession(_ to: String, kind: String?, reply: JSONValue, isDelivered: Bool) -> Bool {
        if kind == "session" || Self.isAddress(to) { return true }
        if reply["pin"] != nil || reply["resumedAgentId"] != nil || subagentNames.contains(to)
            || to.wholeMatch(of: /a[0-9a-f]{16}/) != nil { return false }
        return !isDelivered || reply["message"]?.stringValue?.contains("session on this machine") == true
    }

    private mutating func started(_ id: String, input: JSONValue?, answer: String, at date: Date?) -> SessionLine? {
        let task = [input?["background"]?.stringValue, input?["prompt"]?.stringValue]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .joined(separator: "\n\nTask:\n")
        if let proposed = answer.prefixMatch(of: /Proposed ".*?" \(task_id: (\w+)\)/) {
            proposals[String(proposed.1)] = task
            return nil
        }
        guard answer.hasPrefix("Started ") else { return nil }
        let address = answer.firstMatch(of: /\(session_id: ([\w-]+)/).map { String($0.1) }
        let title = Self.title(after: "\"", upTo: "\" (session_id: ", or: "\"", in: answer)
            ?? input?["title"]?.stringValue ?? Self.unknownName
        if let address { titles[address] = title }
        let brief = task.isEmpty ? input?["proposal_id"]?.stringValue.flatMap { proposals[$0] } ?? "" : task
        return SessionLine(id: id, kind: .started, name: title,
                           sessionID: address.flatMap { sessionID($0, process: nil) }, text: brief, at: date,
                           toolCallID: id)
    }

    /// A title may hold quotation marks, so it ends where the sentence goes on.
    private static func title(after opening: String, upTo end: String, or other: String, in text: String) -> String? {
        guard let start = text.range(of: opening)?.upperBound,
              let end = text[start...].range(of: end) ?? text[start...].range(of: other) else { return nil }
        return String(text[start..<end.lowerBound])
    }

    // MARK: - Who

    private static func isAddress(_ to: String) -> Bool { to.hasPrefix("local_") || to.hasPrefix("uds:") }

    private func name(_ address: String?, given: String?) -> String {
        if let given = given?.trimmingCharacters(in: .whitespacesAndNewlines), !given.isEmpty { return given }
        guard let address else { return Self.unknownName }
        return titles[address] ?? localSession(address)?.title ?? (Self.isAddress(address) ? Self.unknownName : address)
    }

    private func sessionID(_ address: String?, process: Int?) -> String? {
        guard let address else { return nil }
        if address.hasPrefix("local_") { return localSession(address)?.id }
        if address.hasPrefix("uds:") { return runningSession(at: String(address.dropFirst(4)), process: process) }
        return UUID(uuidString: address) == nil ? nil : address
    }

    private func runningSession(at socket: String, process: Int?) -> String? {
        let named = Int(URL(fileURLWithPath: socket).deletingPathExtension().lastPathComponent)
        guard let sessionsRoot, let process = process ?? named,
              let data = try? Data(contentsOf: sessionsRoot.appendingPathComponent("\(process).json")),
              let record = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        if let path = record["messagingSocketPath"]?.stringValue, path != socket { return nil }
        return record["sessionId"]?.stringValue
    }
}
