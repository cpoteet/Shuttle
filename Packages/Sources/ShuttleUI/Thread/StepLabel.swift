import Foundation

// See docs/notes/implementation-notes.md#the-working-pill
nonisolated struct StepLabel: Equatable {
    static let hold = 0.6
    static let waiting = "Waiting for you"

    private(set) var shown: String
    private var shownAt: Date

    init(_ text: String, at now: Date) {
        shown = text
        shownAt = now
    }

    /// Returns when to offer the newest step again, if it can't show yet.
    mutating func offer(_ text: String, at now: Date) -> Date? {
        guard text != shown else { return nil }
        let due = shownAt + Self.hold
        guard now >= due || text == Self.waiting else { return due }
        shown = text
        shownAt = now
        return nil
    }
}
