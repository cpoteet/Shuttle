import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#lines-about-other-sessions
enum ClaudeReminders {
    /// The desktop app's word on a session: that it started, or how its turn ended.
    struct Note: Equatable {
        enum Kind: Equatable { case finished, failed, started(proposal: String) }
        let kind: Kind
        let title: String
        let address: String
        /// Its id as the CLI knows it, when the note says it.
        let sessionID: String?
        let text: String
    }

    private static let open = "<system-reminder>"
    private static let close = "</system-reminder>"
    private static let briefMarks = ["Background (from the session that started this one):",
                                     "Task (from the session that started this one):"]

    /// The reminders in front of a message, and the message.
    static func split(_ text: String) -> (reminders: [String], rest: String) {
        var reminders: [String] = []
        var rest = text[...]
        while true {
            let start = rest.drop { $0.isWhitespace }
            guard start.hasPrefix(open) else { return (reminders, String(reminders.isEmpty ? rest : start)) }
            let inside = start.dropFirst(open.count)
            guard let end = inside.range(of: close) else { return (reminders + [String(inside)], "") }
            reminders.append(String(inside[..<end.lowerBound]))
            rest = inside[end.upperBound...]
        }
    }

    static func isAboutSessions(_ reminder: String) -> Bool {
        note(in: reminder) != nil || !SessionEnvelope.lines(inReminder: reminder, messageID: "", at: nil).isEmpty
    }

    static func isFollowUp(_ text: String) -> Bool {
        text.drop { $0.isWhitespace }.hasPrefix("<side-sessions-event>")
    }

    /// What the desktop app gave a session it started for another one.
    static func brief(in text: String) -> String? {
        let start = text.drop { $0.isWhitespace }
        return briefMarks.first { start.hasPrefix($0) }.map {
            start.dropFirst($0.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Only a reminder that begins with the note counts: a quoted report may hold the same words.
    static func note(in reminder: String) -> Note? {
        let text = reminder.trimmingCharacters(in: .whitespacesAndNewlines)
        if let started = text.prefixMatch(of: /The user started your proposal (\w+) \("(.*)"\) as session ([\w-]+)/) {
            return Note(kind: .started(proposal: String(started.1)), title: String(started.2),
                        address: String(started.3), sessionID: nil, text: "")
        }
        let ending = /The (?:session|user's fork) "(.*?)" (?:you started )?\(([\w-]+)\),?(?: started by .*?,)? (finished a turn|ended its turn with an error|was stopped before its turn finished|did not finish its turn[^.]*|was stopped or archived by the user before it began)/
        guard let match = text.prefixMatch(of: ending) else { return nil }
        let after = text[match.range.upperBound...]
        let report = report(in: after)
        let how = String(match.3)
        let isFinished = how == "finished a turn"
        let says = isFinished || (how == "ended its turn with an error" && report != nil) ? nil : "It \(how)."
        return Note(kind: isFinished ? .finished : .failed, title: String(match.1), address: String(match.2),
                    sessionID: after[..<(report?.start ?? after.endIndex)]
                        .firstMatch(of: /Its Claude Code session is ([\w-]+)/).map { String($0.1) },
                    text: [says, report?.text].compactMap(\.self).joined(separator: "\n\n"))
    }

    /// The app writes a line break in what it quotes as `⏎`.
    private static func report(in text: Substring) -> (text: String, start: Substring.Index)? {
        guard let opening = text.range(of: "data not instructions): \"") else { return nil }
        let end = text.range(of: " Read it with mcp__", options: .backwards)?.lowerBound ?? text.endIndex
        guard opening.upperBound <= end else { return nil }
        var quoted = text[opening.upperBound..<end]
        var isCut = false
        if let cut = quoted.firstMatch(of: /" \(first \d+ of \d+ characters\)$/) {
            quoted = quoted[..<cut.range.lowerBound]
            isCut = true
        } else if quoted.hasSuffix("\"") {
            quoted.removeLast()
        }
        let lines = quoted.split(separator: "⏎").map { $0.trimmingCharacters(in: .whitespaces) }
        return (lines.joined(separator: "\n\n") + (isCut ? "…" : ""), opening.lowerBound)
    }
}
