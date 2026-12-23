import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

@Suite struct CodexWireDriftTests {
    private static func unrecognized(_ name: String) -> [DriftFinding] {
        [DriftFinding(name: name, reason: .unrecognized)]
    }

    /// Every `{dir,t,msg}` capture; rollout files are not captures and are left out.
    static let captures: [String] = {
        let urls = Bundle.module.urls(forResourcesWithExtension: "jsonl", subdirectory: "Fixtures") ?? []
        return urls.map { $0.deletingPathExtension().lastPathComponent }
            .filter { (try? FixtureReplay.load($0)) != nil }
            .sorted()
    }()

    @Test func everyFixtureLineIsClassified() throws {
        var found: Set<String> = []
        var messages = 0
        for capture in Self.captures {
            for line in try FixtureReplay.load(capture) where line.direction == .server {
                guard let method = line.method, !CodexMessage.droppedNotifications.contains(method) else { continue }
                let incoming: CodexIncoming = line.id.map { .serverRequest(id: $0, method: method, params: line.params) }
                    ?? .notification(method: method, params: line.params)
                messages += 1
                for finding in CodexWireDrift.findings(in: incoming) {
                    found.insert("\(finding.name) in \(capture)")
                }
            }
        }
        #expect(Self.captures.count > 50)
        #expect(messages > 2000)
        #expect(found.sorted() == [])
    }

    @Test func listsDoNotOverlap() {
        #expect(CodexWireDrift.handledNotifications.intersection(CodexWireDrift.ignoredNotifications).isEmpty)
        #expect(CodexWireDrift.handledItems.intersection(CodexWireDrift.ignoredItems).isEmpty)
    }

    @Test func newNotificationIsReported() {
        #expect(CodexWireDrift.findings(in: .notification(method: "brand/new", params: [:]))
            == Self.unrecognized("notification:brand/new"))
    }

    @Test func newServerRequestIsReported() {
        #expect(CodexWireDrift.findings(in: .serverRequest(id: 7, method: "brand/new", params: [:]))
            == [DriftFinding(name: "request:brand/new", reason: .refused)])
    }

    @Test(arguments: ["item/started", "item/completed"])
    func newItemTypeIsReported(_ method: String) {
        let params: JSONValue = ["item": ["id": "i1", "type": "brandNew"]]
        #expect(CodexWireDrift.findings(in: .notification(method: method, params: params))
            == Self.unrecognized("item:brandNew"))
    }

    @Test func knownMessagesReportNothing() {
        let item: JSONValue = ["item": ["id": "i1", "type": "agentMessage"]]
        #expect(CodexWireDrift.findings(in: .notification(method: "item/completed", params: item)).isEmpty)
        #expect(CodexWireDrift.findings(in: .notification(method: "thread/status/changed", params: [:])).isEmpty)
        #expect(CodexWireDrift.findings(in: .serverRequest(id: 1, method: "item/fileChange/requestApproval",
                                                           params: [:])).isEmpty)
        #expect(CodexWireDrift.findings(in: .ended(exitCode: 0, stderrTail: "")).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionRecordsWhatItDoesNotRecognize() async throws {
        let recorder = DriftRecorder(file: nil)
        let harness = try await CodexSessionHarness.open(drift: recorder) { method, _ in
            method == "initialize" ? ["result": ["userAgent": "shuttle/9.9.9 (Mac OS 27.3.0; arm64)"]] : nil
        }
        harness.transport.send(["method": "brand/new", "params": [:]])
        harness.transport.send(["method": "thread/status/changed", "params": [:]])
        harness.transport.send(["id": 99, "method": "brand/newRequest", "params": [:]])
        harness.transport.send(["method": "brand/new", "params": [:]])
        harness.transport.send(["method": "turn/started", "params": ["threadId": .string(CodexSessionHarness.threadID),
                                                                      "turn": ["id": "t1"]]])
        #expect(await harness.log.wait { !$0.isEmpty })
        await harness.session.close()

        let entries = recorder.entries()
        #expect(entries.map(\.name) == ["notification:brand/new", "request:brand/newRequest"])
        #expect(entries.map(\.count) == [2, 1])
        #expect(entries.map(\.cliVersion) == ["9.9.9", "9.9.9"])
        #expect(entries.map(\.engine) == ["codex", "codex"])
    }

    @Test func versionIsReadFromTheUserAgent() {
        #expect(CodexWireDrift.version(inUserAgent: "Shuttle/0.179.0 (Mac OS 27.3.0; arm64) extra") == "0.179.0")
        #expect(CodexWireDrift.version(inUserAgent: "no version here") == nil)
    }
}
