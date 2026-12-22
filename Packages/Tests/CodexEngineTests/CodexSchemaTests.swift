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
    }

    /// The installed server's summary when the check command names one, else the committed one.
    private static func summary() throws -> Summary {
        let named = ProcessInfo.processInfo.environment["SHUTTLE_CODEX_SCHEMA"].map { URL(fileURLWithPath: $0) }
        let committed = Bundle.module.url(forResource: "codex-schema-methods", withExtension: "json",
                                          subdirectory: "Fixtures")
        return try JSONDecoder().decode(Summary.self, from: Data(contentsOf: #require(named ?? committed)))
    }

    static let sent: Set<String> = [
        "account/rateLimits/read", "collaborationMode/list", "config/read", "initialize", "model/list",
        "permissionProfile/list", "review/start", "skills/list", "thread/archive",
        "thread/backgroundTerminals/terminate", "thread/compact/start", "thread/list", "thread/prepareApprovedPlan",
        "thread/read", "thread/resume", "thread/settings/update", "thread/start", "thread/turns/list",
        "turn/interrupt", "turn/start", "turn/steer",
    ]

    private static let received = CodexWireDrift.handledNotifications.union(CodexWireDrift.ignoredNotifications)
        .union(CodexMessage.droppedNotifications).union(CodexWireDrift.handledRequests)

    @Test func everyRequestShuttleSendsIsInTheSchema() throws {
        #expect(try Self.sent.subtracting(Self.summary().clientRequests).sorted() == [])
    }

    @Test func everyMessageShuttleHandlesIsInTheSchema() throws {
        let summary = try Self.summary()
        let notifications = CodexWireDrift.handledNotifications.union(CodexWireDrift.ignoredNotifications)
            .union(CodexMessage.droppedNotifications)
        #expect(notifications.subtracting(summary.serverNotifications).sorted() == [])
        #expect(CodexWireDrift.handledRequests.subtracting(summary.serverRequests).sorted() == [])
        for method in summary.serverRequests.subtracting(CodexWireDrift.handledRequests).sorted() {
            print("UNHANDLED \(method)")
        }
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
