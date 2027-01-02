import Foundation
import Testing
@testable import CodexEngine

// See docs/notes/implementation-notes.md#cli-checks
@Suite struct CodexSchemaTests {
    private struct Summary: Decodable {
        let version: String?
        let clientRequests: Set<String>
        let serverRequests: Set<String>
        let serverNotifications: Set<String>
        let itemTypes: Set<String>
        let commandApproval: Set<String>
        let historyCuts: Set<String>
    }

    private static let named = ProcessInfo.processInfo.environment["SHUTTLE_CODEX_SCHEMA"]
        .map { URL(fileURLWithPath: $0) }
    private static let source = named == nil ? "committed summary" : "installed summary"

    /// The installed server's summary when the check command names one, else the committed one.
    private static func summary() throws -> Summary {
        let committed = Bundle.module.url(forResource: "codex-schema-methods", withExtension: "json",
                                          subdirectory: "Fixtures")
        return try JSONDecoder().decode(Summary.self, from: Data(contentsOf: #require(named ?? committed)))
    }

    static let sent: Set<String> = [
        "account/rateLimits/read", "account/read", "collaborationMode/list", "config/mcpServer/reload", "config/read", "initialize",
        "mcpServer/oauth/login", "mcpServer/tool/call", "mcpServerStatus/list", "model/list",
        "permissionProfile/list", "review/start", "skills/list", "thread/approveGuardianDeniedAction",
        "thread/archive",
        "thread/backgroundTerminals/terminate", "thread/compact/start", "thread/fork", "thread/list", "thread/name/set",
        "thread/prepareApprovedPlan", "thread/read", "thread/resume", "thread/revert", "thread/settings/update",
        "thread/start",
        "thread/turns/list", "turn/interrupt", "turn/start", "turn/steer",
    ]

    private static let received = CodexWireDrift.handledNotifications.union(CodexWireDrift.ignoredNotifications)
        .union(CodexMessage.droppedNotifications).union(CodexWireDrift.handledRequests)

    @Test func everyRequestShuttleSendsIsInTheSchema() throws {
        let summary = try Self.summary()
        try #require(Self.sent.subtracting(summary.clientRequests).sorted() == [])
        print("REAL SCHEMA requests, \(Self.source): all \(Self.sent.count) that Shuttle sends are there")
    }

    @Test func everyMessageShuttleHandlesIsInTheSchema() throws {
        let summary = try Self.summary()
        let notifications = CodexWireDrift.handledNotifications.union(CodexWireDrift.ignoredNotifications)
            .union(CodexMessage.droppedNotifications)
        let goneNotifications = notifications.subtracting(summary.serverNotifications).sorted()
        let goneRequests = CodexWireDrift.handledRequests.subtracting(summary.serverRequests).sorted()
        #expect(goneNotifications == [])
        #expect(goneRequests == [])
        for method in summary.serverRequests.subtracting(CodexWireDrift.handledRequests).sorted() {
            print("UNHANDLED \(method)")
        }
        guard goneNotifications.isEmpty, goneRequests.isEmpty else { return }
        print("REAL SCHEMA messages, \(Self.source): all \(notifications.count) notifications and "
            + "\(CodexWireDrift.handledRequests.count) requests that Shuttle knows are there")
    }

    /// Fails for a new type on purpose: the thread shows nothing for an item Shuttle doesn't know.
    @Test func everyItemTypeIsKnown() throws {
        let types = try Self.summary().itemTypes
        let known = CodexWireDrift.handledItems.union(CodexWireDrift.ignoredItems).union(CodexWireDrift.unseenItems)
        try #require(types.subtracting(known).sorted() == [])
        try #require(known.subtracting(types).sorted() == [])
        print("REAL SCHEMA items, \(Self.source): all \(types.count) types are known")
    }

    @Test func everyFieldOfACommandApprovalIsInTheSchema() throws {
        let read: Set<String> = ["command", "itemId", "kind", "kind=writeStdin", "networkApprovalContext",
                                 "networkApprovalContext.host", "networkApprovalContext.protocol", "reason", "threadId"]
        try #require(read.subtracting(try Self.summary().commandApproval).sorted() == [])
        print("REAL SCHEMA command approvals, \(Self.source): all \(read.count) parts that Shuttle reads are there")
    }

    /// A server that ignored one would copy or keep too much without a word.
    @Test func forksAndRevertsCanEndAtATurn() throws {
        let sent: Set<String> = ["thread/fork.lastTurnId", "thread/revert.beforeTurnId"]
        try #require(sent.subtracting(try Self.summary().historyCuts).sorted() == [])
        print("REAL SCHEMA history cuts, \(Self.source): both that Shuttle sends are there")
    }

    /// Every method-shaped literal in the engine's sources is one Shuttle sends or one it receives.
    @Test func sentListMatchesTheSources() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/CodexEngine")
        var literals: Set<String> = []
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: /"([a-z][A-Za-z]*(?:\/[A-Za-z]+)+)"/) { literals.insert(String(match.1)) }
        }
        #expect(literals.subtracting(Self.received).subtracting(Self.sent).sorted() == [])
        #expect(Self.sent.subtracting(literals).sorted() == ["initialize"])
    }
}
