import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#plan-usage-from-the-cli
enum ClaudeUsage {
    /// `get_usage` requests use ids of their own, outside the `shuttle-<n>` counter.
    static let requestIDPrefix = "shuttle-usage-"

    // See docs/notes/implementation-notes.md#plan-usage-from-the-cli
    static func requestLine(id: String) throws -> Data {
        try ClaudeControl.requestLine(id: id, request: ["subtype": "get_usage", "skip_behaviors": true, "detached": true])
    }

    /// Reads only `subscription_type` and `rate_limits.limits`; nil when no limit can be read.
    static func planUsage(fromGetUsage payload: JSONValue, planName fallback: String? = nil,
                          readAt: Date) -> PlanUsage? {
        let windows = (payload["rate_limits"]?["limits"]?.arrayValue ?? []).compactMap(window(fromLimit:))
        guard !windows.isEmpty else { return nil }
        return PlanUsage(planName: planName(payload["subscription_type"]?.stringValue) ?? fallback, windows: windows,
                         readAt: readAt, isComplete: true)
    }

    /// A partial reading from a `rate_limit_event`; nil when it names no known window.
    static func planUsage(fromRateLimit windows: [WireRateLimitWindow], planName: String? = nil,
                          readAt: Date) -> PlanUsage? {
        let known: [(order: Int, window: UsageWindow)] = windows.compactMap { wire in
            let kind: (key: String, title: String, order: Int)? = switch wire.name {
            case "five_hour": (sessionKey, sessionTitle, 0)
            case "seven_day": (weeklyAllKey, weeklyAllTitle, 1)
            default: nil
            }
            guard let kind else { return nil }
            return (kind.order, UsageWindow(key: kind.key, title: kind.title, fraction: wire.utilization,
                                            resetsAt: wire.resetsAt.map { Date(timeIntervalSince1970: $0) },
                                            severity: severity(rateLimitStatus: wire.status)))
        }
        guard !known.isEmpty else { return nil }
        return PlanUsage(planName: planName, windows: known.sorted { $0.order < $1.order }.map(\.window),
                         readAt: readAt, isComplete: false)
    }

    /// "max" and "Claude Max" both read "Max"; nil for no name.
    static func planName(_ raw: String?) -> String? {
        guard var name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        if name.lowercased().hasPrefix("claude ") {
            name = String(name.dropFirst("claude ".count)).trimmingCharacters(in: .whitespaces)
        }
        guard let first = name.first else { return nil }
        return first.uppercased() + name.dropFirst()
    }

    // MARK: - Helpers

    private static let sessionKey = "session"
    private static let sessionTitle = "5-hour limit"
    private static let weeklyAllKey = "weekly_all"
    private static let weeklyAllTitle = "Weekly · all models"

    private static func window(fromLimit limit: JSONValue) -> UsageWindow? {
        guard let percent = limit["percent_precise"]?.numberValue ?? limit["percent"]?.numberValue else { return nil }
        let key: String
        let title: String
        switch limit["kind"]?.stringValue {
        case "session":
            (key, title) = (sessionKey, sessionTitle)
        case "weekly_all":
            (key, title) = (weeklyAllKey, weeklyAllTitle)
        case "weekly_scoped":
            let modelName = nonEmpty(limit["scope"]?["model"]?["display_name"]?.stringValue)
            guard let scope = nonEmpty(limit["scope_key"]?.stringValue) ?? modelName?.lowercased() else { return nil }
            (key, title) = ("weekly_scoped:\(scope)", "Weekly · \(modelName ?? scope)")
        default:
            return nil
        }
        let severity: UsageSeverity = switch limit["severity"]?.stringValue {
        case "warning": .warning
        case "critical": .critical
        default: .normal
        }
        return UsageWindow(key: key, title: title, fraction: percent / 100,
                           resetsAt: limit["resets_at"]?.stringValue.flatMap(WireTimestamp.parse), severity: severity)
    }

    private static func severity(rateLimitStatus status: String?) -> UsageSeverity {
        switch status {
        case "allowed_warning": .warning
        case "rejected": .critical
        default: .normal
        }
    }

    private static func nonEmpty(_ text: String?) -> String? {
        text.flatMap { $0.isEmpty ? nil : $0 }
    }
}
