import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudePeerTests {
    private static func map(_ objects: [[String: Any]], sessionsRoot: URL? = nil) throws -> [EngineEvent] {
        var mapper = ClaudeEventMapper(sessionsRoot: sessionsRoot, localSession: PeerLines.lookup)
        return try objects.flatMap { mapper.map(line: try JSONSerialization.data(withJSONObject: $0)) }
    }

    private static func withRunning(_ record: [String: Any], _ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-peers-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try JSONSerialization.data(withJSONObject: record).write(to: root.appendingPathComponent("11951.json"))
        try body(root)
    }

    // MARK: - Received, live

    @Test func aLiveMessageIsALineBeforeTheTurnItBegins() throws {
        let events = try Self.map([PeerLines.live("ping one"), PeerLines.reply("pong")])
        #expect(events.first == .sessionLine(SessionLine(id: "m-1", kind: .received, name: "probe-parent",
                                                         text: "ping one", at: PeerLines.date)))
        #expect(events.dropFirst().first == .turnStarted(.agent))
    }

    @Test func aMessageWhoseTurnFailsBeforeAnyReplyStillHasATurn() throws {
        let failed: [String: Any] = ["type": "result", "subtype": "error_during_execution", "is_error": true,
                                     "result": "No credit left"]
        let events = try Self.map([PeerLines.live("ping one"), failed])
        #expect(events.dropFirst().first == .turnStarted(.agent))
        guard case .turnFinished(let usage) = events.last else {
            Issue.record("no end: \(events)")
            return
        }
        #expect(usage.outcome == .failed(message: "No credit left"))
    }

    @Test(arguments: [("/tmp/cc-socks/11951.sock", PeerLines.parentID), ("/tmp/cc-socks/other.sock", nil)])
    func aLiveSenderIsFoundByItsProcess(_ socket: String, _ sessionID: String?) throws {
        try Self.withRunning(["sessionId": PeerLines.parentID, "messagingSocketPath": socket]) { root in
            let events = try Self.map([PeerLines.live("a")], sessionsRoot: root)
            #expect(PeerLines.lines(events).map(\.sessionID) == [sessionID])
        }
    }

    @Test func aReplayOfTheUsersOwnMessageOrASubagentsReportIsNoLine() throws {
        #expect(try Self.map([PeerLines.user("hello", ["isReplay": true])]).isEmpty)
        let report = "Another Claude session sent a message:\n<agent-message from=\"a1\">\nI read "
            + PeerLines.wrapped("x", from: "local_x", name: "y") + "\n</agent-message>"
        #expect(try Self.map([PeerLines.user(report, ["isReplay": true, "origin": ["kind": "peer", "from": "a1",
                                                                                   "body": "x"]])]).isEmpty)
    }

    @Test func aHeldMessageSaysWhoItIsFrom() throws {
        var hold: [String: Any] = ["type": "system", "subtype": "peer_message_hold", "state": "held", "hold_id": "h-1",
                                   "message_uuid": "u-1", "lane": "socket", "from": PeerLines.socket,
                                   "from_name": "tx-bypass", "cause": "mode-mismatch", "timestamp": PeerLines.time]
        #expect(try Self.map([hold]) == [.sessionLine(SessionLine(id: "h-1", kind: .held, name: "tx-bypass",
                                                                  at: PeerLines.date))])
        hold["state"] = "released"
        #expect(try Self.map([hold]).isEmpty)
        #expect(try ClaudeWireDrift.findings(in: JSONSerialization.data(withJSONObject: hold), decoded: false).isEmpty)
    }

    // MARK: - Sent

    @Test func aMessageToASessionStandsInForItsCall() throws {
        let events = try Self.map([
            PeerLines.call("SendMessage", ["to": "probe-child", "message": "ping", "summary": "Ping"]),
            PeerLines.result(try PeerLines.answer([
                "success": true, "message": "“ping” → probe-child (another Claude session on this machine; idle)",
                "msg_id": "m-2"])),
        ])
        #expect(events.suffix(1) == [.sessionLine(SessionLine(
            id: "toolu_1", kind: .sent(failure: nil), name: "probe-child", text: "ping", at: PeerLines.date,
            toolCallID: "toolu_1"))])
        #expect(!events.contains { if case .toolResult = $0 { true } else { false } })
    }

    @Test func aMessageToASocketTakesTheNameFromTheAnswer() throws {
        let line = PeerLines.lines(try Self.map([
            PeerLines.call("SendMessage", ["to": PeerLines.socket, "message": "a → b (c)"]),
            PeerLines.result(try PeerLines.answer([
                "success": true, "message": "“a → b (c)” → probe-child (another Claude session on this machine; idle)"])),
        ])).first
        #expect(line?.name == "probe-child")
    }

    @Test func aMessageThroughTheDesktopAppTakesTheTitleFromTheAnswer() throws {
        let forwarded = "Forwarded to Claude Desktop's session messaging: Message queued for session "
            + "\(PeerLines.desktopChild) (\"Draw \"the\" beds\"): that session is busy. (delivery: queued)"
        let line = PeerLines.lines(try Self.map([
            PeerLines.call("SendMessage", ["to": PeerLines.desktopChild, "message": "go", "recipient_kind": "session"]),
            PeerLines.result(try PeerLines.answer(["success": true, "message": forwarded])),
        ])).first
        #expect(line?.name == "Draw \"the\" beds")
        #expect(line?.sessionID == PeerLines.childID)
        #expect(line?.kind == .sent(failure: nil))
    }

    @Test(arguments: [false, true]) func aMessageThatCannotBeDeliveredSaysWhy(_ isError: Bool) throws {
        let line = PeerLines.lines(try Self.map([
            PeerLines.call("SendMessage", ["to": "x", "message": "go"]),
            PeerLines.result(try PeerLines.answer([
                "success": false, "message": "No agent named 'x' is reachable.\nUse ListAgents to see who is."]), isError: isError),
        ])).first
        #expect(line?.kind == .sent(failure: "No agent named 'x' is reachable."))
        #expect(line?.name == "x")
    }

    @Test(arguments: ["a1ff0946dede232a5", "reviewer"])
    func aMessageToASubagentStaysAToolRow(_ to: String) throws {
        for answer: [String: Any] in [
            ["success": true, "message": "Message queued for delivery to \(to)", "pin": ["id": to]],
            ["success": false, "message": "\(to) has ended."],
        ] {
            let events = try Self.map([
                PeerLines.call("Agent", ["description": "Review", "name": "reviewer", "prompt": "p"], id: "toolu_0"),
                PeerLines.call("SendMessage", ["to": to, "message": "go"]),
                PeerLines.result(try PeerLines.answer(answer)),
            ])
            #expect(PeerLines.lines(events).isEmpty)
            #expect(events.contains { if case .toolResult = $0 { true } else { false } })
        }
    }

    @Test func aDeniedMessageStaysAToolRow() throws {
        let events = try Self.map([
            PeerLines.call("SendMessage", ["to": PeerLines.desktopChild, "message": "go"]),
            PeerLines.result("The user doesn't want to proceed.", isError: true),
        ])
        #expect(PeerLines.lines(events).isEmpty)
    }

    // MARK: - Started

    @Test func aStartedSessionShowsItsBrief() throws {
        let events = try Self.map([
            PeerLines.call("mcp__ccd_session__start_session",
                           ["title": "Draw the beds", "background": "A small garden.", "prompt": "Draw three beds."]),
            PeerLines.result("Started session \"Draw the beds\" (session_id: \(PeerLines.desktopChild), name: beds). "
                + "It runs on its own."),
        ])
        #expect(events.suffix(1) == [.sessionLine(SessionLine(
            id: "toolu_1", kind: .started, name: "Draw the beds", sessionID: PeerLines.childID,
            text: "A small garden.\n\nTask:\nDraw three beds.", at: PeerLines.date, toolCallID: "toolu_1"))])
    }

    @Test func shuttlesOwnToolReadsTheSame() throws {
        let call = PeerLines.call("mcp__shuttle__start_session", ["title": "Draw the beds", "prompt": "Draw."])
        #expect(try PeerLines.lines(Self.map([
            call, PeerLines.result("Started session \"Draw the beds 2\" (session_id: \(PeerLines.childID))."),
        ])).first == SessionLine(id: "toolu_1", kind: .started, name: "Draw the beds 2", sessionID: PeerLines.childID,
                                 text: "Draw.", at: PeerLines.date, toolCallID: "toolu_1"))
        #expect(try PeerLines.lines(Self.map([call, PeerLines.result("The user chose “Not now”.")])).isEmpty)
        #expect(try PeerLines.lines(Self.map([call, PeerLines.result("Started nothing.", isError: true)])).isEmpty)
    }
}
