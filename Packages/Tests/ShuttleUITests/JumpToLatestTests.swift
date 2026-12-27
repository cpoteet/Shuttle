import Foundation
import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct JumpToLatestTests {
    private static func scrolled(up points: CGFloat) -> ScrollFollow {
        var follow = ScrollFollow()
        follow.readerScrolled(.moved(by: -points, distanceFromBottom: points))
        return follow
    }

    @Test func onlyAReaderWhoLeftTheEndIsAway() {
        #expect(!ScrollFollow().isAway)
        #expect(!Self.scrolled(up: 60).isAway)
        #expect(Self.scrolled(up: 400).isAway)

        var growing = ScrollFollow()
        _ = growing.scrolled(to: ScrollMetrics(contentHeight: 2_000, containerHeight: 600, offset: 0,
                                               distanceFromBottom: 1_400))
        #expect(!growing.isAway)
    }

    @Test func aReplyThatGrowsPastAReaderNearTheEndLeavesThemAway() {
        var follow = Self.scrolled(up: 60)
        _ = follow.scrolled(to: ScrollMetrics(contentHeight: 2_000, containerHeight: 600, offset: 1_000,
                                              distanceFromBottom: 400))
        #expect(follow.isAway)
    }

    @Test func jumpingFollowsAgain() {
        var follow = Self.scrolled(up: 400)
        follow.readerFollows()
        #expect(!follow.isAway && follow.isFollowing)
    }

    @Test(arguments: [true, false])
    func aRowToggledWhileAwayKeepsTheReaderAway(expanding: Bool) {
        var follow = Self.scrolled(up: 400)
        let toggle = follow.readerToggledRow(expanding: expanding)
        #expect(follow.isAway)
        follow.toggleSettled(toggle)
        #expect(follow.isAway)
    }

    @Test func newsShowsOnlyWhileAwayAndGoesAtTheEnd() {
        let end = ThreadEnd()
        end.newsArrived()
        #expect(!end.hasNews)
        end.update(isAway: true)
        #expect(!end.hasNews)
        end.newsArrived()
        #expect(end.hasNews)
        end.update(isAway: true)
        #expect(end.hasNews)
        end.update(isAway: false)
        #expect(!end.hasNews)
    }

    @Test func aChangeOfDensityIsNoNews() {
        let model = SessionModel()
        model.apply(.turnStarted(.agent))
        model.apply(.toolCall(ToolCall(id: "t", name: "Bash", kind: .command, summary: "ls")))
        func trigger(_ density: ThreadDensity) -> ScrollTrigger {
            ScrollTrigger(rows: ThreadRows.build(model: model, density: density), model: model,
                          running: RunningTurn(model: model))
        }
        let before = trigger(.summary)
        #expect(!trigger(.full).hasNews(since: before))
        model.apply(.toolResult(ToolResult(toolCallID: "t", isError: false, text: "a")))
        let afterResult = trigger(.summary)
        #expect(afterResult.hasNews(since: before))
        model.apply(.assistantText(messageID: "m#0", text: "Done"))
        let afterText = trigger(.summary)
        #expect(afterText.hasNews(since: afterResult))
        model.apply(.assistantText(messageID: "m#0", text: "Done, and more"))
        model.apply(.turnFinished(TurnUsage(inputTokens: 1, outputTokens: 1, cacheCreationTokens: 0, cacheReadTokens: 0,
                                            durationMs: 1, outcome: .completed)))
        #expect(trigger(.summary).hasNews(since: afterText))
    }
}
