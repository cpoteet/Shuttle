import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#codex-plan-usage
enum CodexUsage {
    /// A thread's running token sum; `cachedInput` is part of `input`.
    struct TokenTotals: Equatable, Sendable {
        var input: Int
        var cachedInput: Int
        var cacheWriteInput: Int
        var output: Int

        static let zero = TokenTotals(input: 0, cachedInput: 0, cacheWriteInput: 0, output: 0)

        static func - (all: Self, last: Self) -> Self {
            TokenTotals(input: all.input - last.input, cachedInput: all.cachedInput - last.cachedInput,
                        cacheWriteInput: all.cacheWriteInput - last.cacheWriteInput, output: all.output - last.output)
        }
    }

    static func totals(from params: JSONValue) -> TokenTotals? { totals(params["tokenUsage"]?["total"]) }

    /// The sum before the request this one reports.
    static func earlierTotals(from params: JSONValue) -> TokenTotals? {
        guard let all = totals(from: params), let last = totals(params["tokenUsage"]?["last"]) else { return nil }
        return all - last
    }

    private static func totals(_ value: JSONValue?) -> TokenTotals? {
        guard let value, value.objectValue != nil else { return nil }
        return TokenTotals(input: int(value["inputTokens"]) ?? 0, cachedInput: int(value["cachedInputTokens"]) ?? 0,
                           cacheWriteInput: int(value["cacheWriteInputTokens"]) ?? 0,
                           output: int(value["outputTokens"]) ?? 0)
    }

    static func contextUsage(from params: JSONValue) -> ContextUsage? {
        contextUsage(used: params["tokenUsage"]?["last"]?["totalTokens"],
                     window: params["tokenUsage"]?["modelContextWindow"])
    }

    /// The `info` of a saved `token_count` line.
    static func contextUsage(fromRollout info: JSONValue) -> ContextUsage? {
        contextUsage(used: info["last_token_usage"]?["total_tokens"], window: info["model_context_window"])
    }

    private static func contextUsage(used: JSONValue?, window: JSONValue?) -> ContextUsage? {
        guard let used = int(used), let window = int(window), window > 0 else { return nil }
        return ContextUsage(usedTokens: used, windowTokens: window)
    }

    static func turnUsage(from start: TokenTotals, to end: TokenTotals, durationMs: Int?,
                          outcome: TurnOutcome) -> TurnUsage {
        let input = max(0, end.input - start.input)
        let cached = max(0, end.cachedInput - start.cachedInput)
        return TurnUsage(inputTokens: max(0, input - cached), outputTokens: max(0, end.output - start.output),
                         cacheCreationTokens: max(0, end.cacheWriteInput - start.cacheWriteInput),
                         cacheReadTokens: cached, durationMs: durationMs, outcome: outcome)
    }

    /// From an `account/rateLimits/read` reply or an `account/rateLimits/updated` notification; nil without a window.
    static func planUsage(from payload: JSONValue, readAt: Date = Date()) -> PlanUsage? {
        guard let main = payload["rateLimits"], main.objectValue != nil else { return nil }
        var snapshots = [main]
        let mainID = main["limitId"]?.stringValue
        if let others = payload["rateLimitsByLimitId"]?.objectValue {
            snapshots += others.keys.sorted().filter { $0 != mainID }.compactMap { others[$0] }
        }
        let windows = snapshots.flatMap(windows(of:))
        guard !windows.isEmpty else { return nil }
        return PlanUsage(planName: planName(main["planType"]?.stringValue), windows: windows, readAt: readAt,
                         isComplete: true)
    }

    static func windowTitle(minutes: Int) -> String {
        if minutes == 10080 { return "Weekly limit" }
        if minutes >= 1440, minutes % 1440 == 0 { return "\(minutes / 1440)-day limit" }
        if minutes % 60 == 0 { return "\(minutes / 60)-hour limit" }
        return "\(minutes)-minute limit"
    }

    // MARK: - Helpers

    private static func windows(of snapshot: JSONValue) -> [UsageWindow] {
        let limitID = snapshot["limitId"]?.stringValue ?? "default"
        let reached = snapshot["rateLimitReachedType"]?.stringValue != nil
        return ["primary", "secondary"].compactMap { slot in
            guard let window = snapshot[slot], let used = snapshot[slot]?["usedPercent"]?.numberValue else {
                return nil
            }
            let minutes = int(window["windowDurationMins"])
            let fraction = used / 100
            let severity: UsageSeverity = reached ? .critical : fraction >= 0.8 ? .warning : .normal
            return UsageWindow(key: "\(limitID).\(minutes.map(String.init) ?? slot)",
                               title: minutes.map(windowTitle(minutes:)) ?? "Usage limit", fraction: fraction,
                               resetsAt: window["resetsAt"]?.numberValue.map(Date.init(timeIntervalSince1970:)),
                               severity: severity)
        }
    }

    private static func planName(_ type: String?) -> String? {
        guard let type, !type.isEmpty, type != "unknown" else { return nil }
        let words = type.replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    static func int(_ value: JSONValue?) -> Int? {
        value?.numberValue.flatMap { $0.isFinite ? Int(exactly: $0.rounded()) : nil }
    }
}
