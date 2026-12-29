import Foundation
import ShuttleCore
import Testing
@testable import ClaudeEngine

/// Lines as Claude Code 2.1.358 writes them, without what Shuttle doesn't read.
@Suite struct ClaudeScheduleTests {
    private static func result(_ id: String, _ fields: String) -> String {
        #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"\#(id)","type":"tool_result","content":"ok"}]},"#
            + #""parent_tool_use_id":null,"tool_use_result":\#(fields)}"#
    }

    private static func call(_ id: String, _ name: String, _ input: String) -> String {
        #"{"type":"assistant","message":{"id":"m-\#(id)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","#
            + #""name":"\#(name)","input":\#(input)}]},"parent_tool_use_id":null}"#
    }

    private static func turnEnd(_ crons: String) -> String {
        #"{"type":"control_request","request_id":"r1","request":{"subtype":"hook_callback","callback_id":"shuttle-turn-end","#
            + #""input":{"hook_event_name":"Stop","session_crons":\#(crons)}}}"#
    }

    private static func run(_ id: String, _ milliseconds: Double, survives: Bool = true) -> ScheduledRun {
        ScheduledRun(id: id, at: Date(timeIntervalSince1970: milliseconds / 1000), survivesRestart: survives)
    }

    private func runs(_ lines: String...) -> [[ScheduledRun]] {
        var mapper = ClaudeEventMapper()
        return lines.flatMap { mapper.map(line: Data($0.utf8)) }.compactMap {
            if case .scheduledRuns(let runs) = $0 { runs } else { nil }
        }
    }

    @Test func theEndOfATurnListsWhatIsScheduled() {
        #expect(runs(Self.turnEnd("""
            [{"id":"e1b4d6c6","schedule":"17,47 * * * *","recurring":true,"prompt":"say hi","next_fire_at":1798515013499.07},
             {"id":"f49c2588","schedule":"33 22 * * *","recurring":false,"loop":true,"next_fire_at":1798515180000}]
            """), Self.turnEnd("[]")) == [
                [Self.run("e1b4d6c6", 1_798_515_013_499.07), Self.run("loop", 1_798_515_180_000, survives: false)], [],
            ])
    }

    /// An interrupted turn ends without a list.
    @Test func whatACallSchedulesCountsAtOnce() {
        #expect(runs(
            Self.call("t1", "CronCreate", #"{"cron":"13 1 29 12 *","prompt":"say bye","recurring":false}"#),
            Self.result("t1", #"{"id":"8359daa7","recurring":false,"durable":false,"nextFireAt":1798524780000}"#),
            Self.call("t2", "ScheduleWakeup", #"{"delaySeconds":60}"#),
            Self.result("t2", #"{"scheduledFor":1798513980000,"clampedDelaySeconds":60}"#),
            Self.call("t3", "CronDelete", #"{"id":"8359daa7"}"#),
            Self.result("t3", #"{"id":"8359daa7"}"#),
            Self.call("t4", "ScheduleWakeup", #"{"stop":true}"#),
            Self.result("t4", #"{"scheduledFor":0,"stopped":true}"#)) == [
                [Self.run("8359daa7", 1_798_524_780_000)],
                [Self.run("8359daa7", 1_798_524_780_000), Self.run("loop", 1_798_513_980_000, survives: false)],
                [Self.run("loop", 1_798_513_980_000, survives: false)],
                [],
            ])
    }

    @Test func aResumedSessionSaysWhatItRestored() throws {
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"shuttle-initialize","#
            + #""response":{"work_in_flight":{"session_cron_list":[{"id":"b18725ca","#
            + #""recurring":false,"next_fire_at":1798524720000}]}}}}"#
        guard case .controlResponse(_, .success(let payload))? = ClaudeWireEvent.decode(Data(line.utf8)) else {
            Issue.record("not a reply")
            return
        }
        var mapper = ClaudeEventMapper()
        #expect(mapper.initialized(payload).contains(.scheduledRuns([Self.run("b18725ca", 1_798_524_720_000)])))
        let added = [Self.call("t1", "CronCreate", "{}"), Self.result("t1", #"{"id":"new","nextFireAt":1000}"#)]
            .flatMap { mapper.map(line: Data($0.utf8)) }
        #expect(added.contains(.scheduledRuns([Self.run("b18725ca", 1_798_524_720_000), Self.run("new", 1000)])))
    }

    @Test func theHookIsAskedForAndKnown() throws {
        let line = try JSONDecoder().decode(JSONValue.self, from: ClaudeInitialize.requestLine())
        #expect(line["request"]?["hooks"]?["Stop"]?.arrayValue?.first?["hookCallbackIds"]?.arrayValue
            == ["shuttle-turn-end"])
        #expect(ClaudeWireDrift.findings(in: Data(Self.turnEnd("[]").utf8), decoded: true).isEmpty)
    }
}
