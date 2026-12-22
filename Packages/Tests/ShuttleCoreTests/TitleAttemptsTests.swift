import Testing
@testable import ShuttleCore

struct TitleAttemptsTests {
    private enum Step { case replyStarts, replyEnds, title, failure }

    /// Whether each step asked for a title.
    private func asks(_ steps: Step...) -> [Bool] { run(steps).asks }

    private func run(_ steps: [Step]) -> (asks: [Bool], hasGivenUp: Bool) {
        var attempts = TitleAttempts()
        var asks: [Bool] = []
        for step in steps {
            switch step {
            case .replyStarts: asks.append(attempts.replyStarted())
            case .replyEnds: asks.append(attempts.replyEnded())
            case .title: asks.append(attempts.answered(gotTitle: true))
            case .failure: asks.append(attempts.answered(gotTitle: false))
            }
        }
        return (asks, attempts.hasGivenUp)
    }

    @Test func asksOnceWhenTheFirstReplyStarts() {
        #expect(asks(.replyStarts, .replyStarts) == [true, false])
    }

    @Test func aReplyThatShowedNothingAsksForNothing() {
        #expect(asks(.replyEnds, .replyStarts) == [false, true])
    }

    @Test func neverAsksAgainAfterATitle() {
        #expect(asks(.replyStarts, .title, .replyEnds, .replyStarts) == [true, false, false, false])
        #expect(asks(.replyStarts, .replyEnds, .title, .replyStarts) == [true, false, false, false])
    }

    @Test func aFailureBeforeTheReplysEndIsRetriedAtTheEnd() {
        #expect(asks(.replyStarts, .failure, .replyStarts, .replyEnds, .replyEnds) == [true, false, false, true, false])
    }

    @Test func aFailureAfterTheReplysEndIsRetriedAtOnce() {
        #expect(asks(.replyStarts, .replyEnds, .failure, .replyEnds) == [true, false, true, false])
    }

    @Test func theSecondTryCanSucceed() {
        let result = run([.replyStarts, .failure, .replyEnds, .title, .replyStarts, .replyEnds])
        #expect(result.asks == [true, false, true, false, false, false])
        #expect(!result.hasGivenUp)
    }

    @Test func neverAsksAfterTwoFailures() {
        let result = run([.replyStarts, .failure, .replyEnds, .failure, .replyEnds, .replyStarts])
        #expect(result.asks == [true, false, true, false, false, false])
        #expect(result.hasGivenUp)
        #expect(!run([.replyStarts, .failure]).hasGivenUp)
    }
}
