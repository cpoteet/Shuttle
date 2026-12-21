import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

@Suite struct CodexUsageTests {
    @Test func rateLimitsBecomeTwoWindows() throws {
        let payload = try MapperHarness.result("codex-rate-limits", line: 8)
        let readAt = Date(timeIntervalSince1970: 1_797_800_000)
        let usage = try #require(CodexUsage.planUsage(from: payload, readAt: readAt))
        #expect(usage == PlanUsage(planName: "Plus", windows: [
            UsageWindow(key: "codex.300", title: "5-hour limit", fraction: 0.20,
                        resetsAt: Date(timeIntervalSince1970: 1_797_815_513), severity: .normal),
            UsageWindow(key: "codex.10080", title: "Weekly limit", fraction: 0.20,
                        resetsAt: Date(timeIntervalSince1970: 1_798_326_505), severity: .normal),
        ], readAt: readAt, isComplete: true))
    }

    @Test func updateNotificationHasTheSameShape() throws {
        guard case .notification(_, let params) = try MapperHarness.incoming("codex-subagent", line: 20) else {
            Issue.record("not a notification")
            return
        }
        let usage = try #require(CodexUsage.planUsage(from: params))
        #expect(usage.windows.map(\.fraction) == [0.21, 0.20])
        #expect(usage.planName == "Plus")
    }

    @Test func windowTitlesAndSeverity() {
        #expect(CodexUsage.windowTitle(minutes: 300) == "5-hour limit")
        #expect(CodexUsage.windowTitle(minutes: 10080) == "Weekly limit")
        #expect(CodexUsage.windowTitle(minutes: 4320) == "3-day limit")
        #expect(CodexUsage.windowTitle(minutes: 60) == "1-hour limit")
        #expect(CodexUsage.windowTitle(minutes: 90) == "90-minute limit")

        let payload: JSONValue = ["rateLimits": [
            "limitId": "codex", "planType": "unknown", "rateLimitReachedType": nil,
            "primary": ["usedPercent": 85, "windowDurationMins": 300, "resetsAt": nil],
            "secondary": nil,
        ]]
        let usage = CodexUsage.planUsage(from: payload)
        #expect(usage?.planName == nil)
        #expect(usage?.windows.map(\.severity) == [.warning])
        #expect(usage?.windows.first?.resetsAt == nil)

        let reached: JSONValue = ["rateLimits": [
            "limitId": "codex", "planType": "pro", "rateLimitReachedType": "rate_limit_reached",
            "primary": ["usedPercent": 40, "windowDurationMins": 300, "resetsAt": 1],
        ]]
        #expect(CodexUsage.planUsage(from: reached)?.windows.map(\.severity) == [.critical])
        #expect(CodexUsage.planUsage(from: reached)?.planName == "Pro")
        #expect(CodexUsage.planUsage(from: ["rateLimits": ["limitId": "codex"]]) == nil)
    }

    @Test func contextFromLastTokens() throws {
        guard case .notification(_, let params) = try MapperHarness.incoming("codex-turn-command-edit-plan",
                                                                             line: 113) else {
            Issue.record("not a notification")
            return
        }
        #expect(CodexUsage.contextUsage(from: params) == ContextUsage(usedTokens: 21545, windowTokens: 258_400))
    }

    @Test func turnUsageSubtractsCachedInput() throws {
        guard case .notification(_, let params) = try MapperHarness.incoming("codex-turn-command-edit-plan",
                                                                             line: 113) else {
            Issue.record("not a notification")
            return
        }
        let total = try #require(CodexUsage.totals(from: params))
        let usage = CodexUsage.turnUsage(from: .zero, to: total, durationMs: 26677, outcome: .completed)
        #expect(usage.inputTokens == 20688)
        #expect(usage.cacheReadTokens == 116_955)
        #expect(usage.cacheCreationTokens == 0)
        #expect(usage.outputTokens == 525)
        #expect(usage.durationMs == 26677)
    }

    @Test func turnUsageIsTheDeltaSinceTheTurnStarted() {
        let start = CodexUsage.TokenTotals(input: 100, cachedInput: 40, cacheWriteInput: 5, output: 10)
        let end = CodexUsage.TokenTotals(input: 300, cachedInput: 150, cacheWriteInput: 7, output: 30)
        let usage = CodexUsage.turnUsage(from: start, to: end, durationMs: nil, outcome: .interrupted)
        #expect(usage.inputTokens == 90)
        #expect(usage.cacheReadTokens == 110)
        #expect(usage.cacheCreationTokens == 2)
        #expect(usage.outputTokens == 20)
    }

    @Test func resumedTotalIsTheNextTurnsBaseline() {
        var mapper = CodexEventMapper(threadID: "t")
        func tokens(_ input: Int, _ cached: Int, _ output: Int) -> CodexIncoming {
            .notification(method: "thread/tokenUsage/updated", params: [
                "threadId": "t",
                "tokenUsage": [
                    "total": ["totalTokens": .number(Double(input + output)), "inputTokens": .number(Double(input)),
                              "cachedInputTokens": .number(Double(cached)), "cacheWriteInputTokens": 0,
                              "outputTokens": .number(Double(output))],
                    "last": ["totalTokens": 50], "modelContextWindow": 1000,
                ],
            ])
        }
        _ = mapper.map(tokens(1000, 400, 100))
        _ = mapper.map(.notification(method: "turn/started", params: ["threadId": "t", "turn": ["id": "u"]]))
        _ = mapper.map(tokens(1500, 800, 130))
        let events = mapper.map(.notification(method: "turn/completed", params: [
            "threadId": "t", "turn": ["id": "u", "status": "completed", "durationMs": 9],
        ]))
        let usage = events.compactMap(\.turnFinished).first
        #expect(usage?.inputTokens == 100)
        #expect(usage?.cacheReadTokens == 400)
        #expect(usage?.outputTokens == 30)
    }
}
