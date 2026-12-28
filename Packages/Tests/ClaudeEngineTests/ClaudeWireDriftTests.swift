import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

@Suite struct ClaudeWireDriftTests {
    private static func findings(_ object: [String: Any]) throws -> [DriftFinding] {
        let line = try FixtureLine.data(object)
        return ClaudeWireDrift.findings(in: line, decoded: ClaudeWireEvent.decode(line) != nil)
    }

    private static func unrecognized(_ name: String) -> [DriftFinding] {
        [DriftFinding(name: name, reason: .unrecognized)]
    }

    @Test func everyFixtureLineIsClassified() throws {
        var found: Set<String> = []
        var lines = 0
        for fixture in FixtureReplayTests.fixtures {
            for line in try FixtureLine.lines(fixture) {
                lines += 1
                for finding in ClaudeWireDrift.findings(in: line, decoded: ClaudeWireEvent.decode(line) != nil) {
                    found.insert("\(finding.reason.rawValue) \(finding.name) in \(fixture)")
                }
            }
        }
        #expect(lines > 5000)
        #expect(found.sorted() == [])
    }

    @Test func listsDoNotOverlap() {
        #expect(ClaudeWireDrift.handled.intersection(ClaudeWireDrift.ignored).isEmpty)
        #expect(ClaudeWireDrift.mustDecode.isSubset(of: ClaudeWireDrift.handled))
    }

    @Test func theSixIgnoredTypesAreListed() {
        #expect(ClaudeWireDrift.ignored.isSuperset(of: [
            "system:thinking_tokens", "type:tool_progress", "system:task_summary", "system:post_turn_summary",
            "system:session_title_changed", "type:conversation_reset",
        ]))
    }

    /// Seen at startup on 2.1.352 when the user has hooks; no fixture holds them.
    @Test func hookLinesAreIgnored() throws {
        for subtype in ["hook_started", "hook_response"] {
            var object = try FixtureLine.object(type: "system", subtype: "init")
            object["subtype"] = subtype
            #expect(try Self.findings(object).isEmpty)
        }
    }

    /// The shapes 2.1.358 sent; no fixture holds them. See docs/notes/implementation-notes.md#drift-record
    @Test func pluginInterfaceAndGitLinesAreIgnored() throws {
        let lines: [[String: Any]] = [
            ["subtype": "ui_invalidate"],
            ["subtype": "ui_log", "plugin": "probe", "text": "hi"],
            ["subtype": "ui_status", "plugin": "probe", "text": "hi"],
            ["subtype": "ui_toast", "plugin": "probe", "text": "hi", "timeout_ms": 4000],
            ["subtype": "ui_panes", "panes": [["id": "probe", "title": "Probe", "plugin": "probe"]],
             "shown_id": "probe"],
            ["subtype": "vcs_state_changed", "kind": "commit", "branch": "main", "cwd": "/tmp/project"],
        ]
        for line in lines {
            #expect(try Self.findings(line.merging(["type": "system"]) { $1 }).isEmpty)
        }
    }

    @Test func theListOfArtifactsIsIgnored() throws {
        #expect(try Self.findings(["type": "system", "subtype": "session_metadata", "metadata": ["artifacts": [
            ["url": "https://claude.ai/artifact/ExampleExampleExample1", "title": "Test page", "kind": "frame"],
        ]]]).isEmpty)
    }

    @Test func pingIsIgnored() throws {
        #expect(try Self.findings(["type": "stream_event", "event": ["type": "ping"]]).isEmpty)
    }

    @Test func newTopLevelTypeIsReported() throws {
        var object = try FixtureLine.object(type: "result")
        object["type"] = "brand_new"
        #expect(try Self.findings(object) == Self.unrecognized("type:brand_new"))
    }

    @Test func newSystemSubtypeIsReported() throws {
        var object = try FixtureLine.object(type: "system", subtype: "init")
        object["subtype"] = "brand_new"
        #expect(try Self.findings(object) == Self.unrecognized("system:brand_new"))
    }

    @Test func newControlRequestIsReported() throws {
        var object = try FixtureLine.object(type: "control_request", fixture: "claude-permission-prompt-write")
        var request = try #require(object["request"] as? [String: Any])
        request["subtype"] = "brand_new"
        object["request"] = request
        #expect(try Self.findings(object) == [DriftFinding(name: "control_request:brand_new", reason: .refused)])
    }

    @Test func newContentBlockIsReportedOnce() throws {
        var object = try FixtureLine.object(type: "assistant")
        var message = try #require(object["message"] as? [String: Any])
        message["content"] = [["type": "brand_new"], ["type": "text", "text": "hi"], ["type": "brand_new"]]
        object["message"] = message
        #expect(try Self.findings(object) == Self.unrecognized("block:brand_new"))
    }

    @Test func newStreamEventAndDeltaAreReported() throws {
        var object = try FixtureLine.object(type: "stream_event", fixture: "claude-partial-messages") {
            (($0["event"] as? [String: Any])?["delta"] as? [String: Any])?["type"] as? String == "text_delta"
        }
        var event = try #require(object["event"] as? [String: Any])
        event["delta"] = ["type": "brand_new"]
        object["event"] = event
        #expect(try Self.findings(object) == Self.unrecognized("delta:brand_new"))

        event["type"] = "brand_new_event"
        event["delta"] = nil
        object["event"] = event
        #expect(try Self.findings(object) == Self.unrecognized("stream:brand_new_event"))
    }

    @Test func unreadableAssistantLineIsReported() throws {
        var object = try FixtureLine.object(type: "assistant")
        var message = try #require(object["message"] as? [String: Any])
        message["content"] = "not a list"
        object["message"] = message
        #expect(try Self.findings(object) == [DriftFinding(name: "type:assistant", reason: .unreadable)])
    }

    @Test func aReadableLineReportsNothing() throws {
        #expect(try Self.findings(FixtureLine.object(type: "assistant")).isEmpty)
        #expect(try Self.findings(FixtureLine.object(type: "result")).isEmpty)
    }

    @Test func notJSONReportsNothing() {
        #expect(ClaudeWireDrift.findings(in: Data("garbage".utf8), decoded: false).isEmpty)
        #expect(ClaudeWireDrift.findings(in: Data("[1, 2]".utf8), decoded: false).isEmpty)
        #expect(ClaudeWireDrift.findings(in: Data(#"{"no":"type"}"#.utf8), decoded: false).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionRecordsWhatItDoesNotRecognize() async throws {
        try await withTempFolder { folder in
            let recorder = DriftRecorder(file: nil)
            let lines = [
                #"{"type":"system","subtype":"init","claude_code_version":"9.9.9"}"#,
                #"{"type":"brand_new"}"#,
                #"{"type":"system","subtype":"thinking_tokens"}"#,
                #"{"type":"rate_limit_event","rate_limit_info":"changed"}"#,
                #"{"type":"brand_new"}"#,
            ]
            let script = "printf '%s\\n' " + lines.map { "'\($0)'" }.joined(separator: " ")
            let session = try ClaudeLiveSession(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                                                environment: [:], folder: folder, drift: recorder)
            for await _ in session.events {}
            await session.close()

            let entries = recorder.entries()
            #expect(entries.map(\.name) == ["type:brand_new", "type:rate_limit_event"])
            #expect(entries.map(\.reason) == [.unrecognized, .unreadable])
            #expect(entries.map(\.count) == [2, 1])
            #expect(entries.map(\.cliVersion) == ["9.9.9", "9.9.9"])
            #expect(entries.map(\.engine) == ["claude", "claude"])
        }
    }

    @Test func initCarriesTheCLIVersion() throws {
        let line = try FixtureLine.data(FixtureLine.object(type: "system", subtype: "init"))
        guard case .systemInit(let wire) = ClaudeWireEvent.decode(line) else {
            Issue.record("init did not decode")
            return
        }
        #expect(wire.claude_code_version?.hasPrefix("2.1.") == true)
    }
}
