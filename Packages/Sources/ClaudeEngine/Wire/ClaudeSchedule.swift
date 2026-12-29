import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#scheduled-runs
struct ClaudeSchedule {
    static let hookID = "shuttle-turn-end"
    static let hooks: JSONValue = ["Stop": [["hookCallbackIds": [.string(hookID)]]]]
    /// A session has one `/loop` wakeup at most, and its call doesn't name it.
    private static let loopID = "loop"

    private var runs: [ScheduledRun] = []

    /// Everything the session has scheduled, as the `initialize` reply and the hook's input list it.
    mutating func listed(_ crons: JSONValue?) -> [EngineEvent] {
        guard let crons = crons?.arrayValue else { return [] }
        runs = crons.compactMap { cron in
            guard let id = cron["id"]?.stringValue, let time = cron["next_fire_at"]?.numberValue else { return nil }
            return cron["loop"]?.boolValue == true ? Self.wakeup(at: time) : Self.job(id, at: time)
        }
        return [.scheduledRuns(runs)]
    }

    mutating func called(_ tool: String?, result: JSONValue?) -> [EngineEvent] {
        switch tool {
        case "CronCreate":
            guard let id = result?["id"]?.stringValue, let time = result?["nextFireAt"]?.numberValue else { return [] }
            replace(id, with: Self.job(id, at: time))
        case "CronDelete":
            guard let id = result?["id"]?.stringValue else { return [] }
            replace(id, with: nil)
        case "ScheduleWakeup":
            guard let time = result?["scheduledFor"]?.numberValue else { return [] }
            replace(Self.loopID, with: time > 0 ? Self.wakeup(at: time) : nil)
        default:
            return []
        }
        return [.scheduledRuns(runs)]
    }

    private mutating func replace(_ id: String, with run: ScheduledRun?) {
        runs.removeAll { $0.id == id }
        if let run { runs.append(run) }
    }

    private static func job(_ id: String, at milliseconds: Double) -> ScheduledRun {
        ScheduledRun(id: id, at: Date(timeIntervalSince1970: milliseconds / 1000), survivesRestart: true)
    }

    private static func wakeup(at milliseconds: Double) -> ScheduledRun {
        ScheduledRun(id: loopID, at: Date(timeIntervalSince1970: milliseconds / 1000), survivesRestart: false)
    }
}
