// See docs/notes/implementation-notes.md#session-titles
struct TitleAttempts: Equatable {
    private enum Step: Equatable {
        case notAsked
        case askedOnce(replyEnded: Bool)
        /// Waits for the reply's end.
        case failedOnce
        case askedTwice
        case named
        case failedTwice
    }

    private var step = Step.notAsked
    /// False while only listings failed, which says nothing about the title.
    var hasReachedAgent = false

    var hasGivenUp: Bool { step == .failedTwice }

    /// Each returns whether to ask now.
    mutating func replyStarted() -> Bool {
        guard step == .notAsked else { return false }
        step = .askedOnce(replyEnded: false)
        return true
    }

    mutating func replyEnded() -> Bool {
        switch step {
        case .askedOnce:
            step = .askedOnce(replyEnded: true)
            return false
        case .failedOnce:
            step = .askedTwice
            return true
        case .notAsked, .askedTwice, .named, .failedTwice:
            return false
        }
    }

    mutating func answered(gotTitle: Bool) -> Bool {
        if gotTitle {
            step = .named
            return false
        }
        switch step {
        case .askedOnce(let replyEnded):
            step = replyEnded ? .askedTwice : .failedOnce
            return replyEnded
        case .askedTwice:
            step = .failedTwice
            return false
        case .notAsked, .failedOnce, .named, .failedTwice:
            return false
        }
    }
}
