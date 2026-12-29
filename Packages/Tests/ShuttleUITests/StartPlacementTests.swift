import Foundation
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct StartPlacementTests {
    private static func placement(_ width: CGFloat, _ height: CGFloat, composer: CGFloat = 130,
                                  panel: PanelPlacement = .hidden, isStart: Bool = true) -> StartPlacement {
        StartPlacement(size: CGSize(width: width, height: height), composerHeight: composer, panel: panel,
                       isStart: isStart)
    }

    /// From the top of the column to the middle of a one-line box: 12 of padding and half of 52.
    private static let boxMiddle: CGFloat = 38
    /// Two lines of greeting and the folder's path.
    private static let greeting: CGFloat = 106

    @Test func theBoxSitsInTheMiddle() {
        let start = Self.placement(980, 728)
        #expect(abs(728 - 130 - start.composerLift + Self.boxMiddle - 364) <= 40)
        #expect(start.art == .ribbon)
    }

    @Test func aPanelOverTheThreadSendsTheBoxDown() {
        let covered = Self.placement(644, 468, panel: .overThread)
        #expect(covered.composerLift == 0 && covered.art == .none)
        #expect(Self.placement(980, 728, panel: .docked).composerLift > 200)
    }

    @Test func artGivesWayBeforeTheGreeting() {
        #expect(Self.placement(640, 560).art == .ribbon)
        #expect(Self.placement(639, 560).art == .mark)
        #expect(Self.placement(640, 559).art == .mark)
        #expect(Self.placement(359, 560).art == .none)
        #expect(Self.placement(640, 439).art == .none)
        for height: CGFloat in [440, 468, 560] {
            let start = Self.placement(640, height)
            #expect(start.composerLift > 0)
            #expect(start.greetingHeight >= Self.greeting && start.greetingHeight <= height - 130 - start.composerLift,
                    "\(height)")
        }
    }

    /// Its second line grows upward from the same bottom edge; then the greeting is near and it grows downward.
    @Test func aGrowingDraftNeverMovesTheGreeting() {
        let empty = Self.placement(980, 728)
        #expect(Self.placement(980, 728, composer: 152).composerLift == empty.composerLift)
        let tall = Self.placement(980, 728, composer: 320)
        #expect(tall.composerLift < empty.composerLift && tall.composerLift > 0)
        #expect(728 - 320 - tall.composerLift == tall.greetingHeight)
        #expect(tall.greetingHeight == empty.greetingHeight && tall.art == empty.art)
        #expect(Self.placement(640, 440, composer: 400).composerLift == 0)
    }

    @Test func aSessionWithMessagesHasNoLift() {
        let running = Self.placement(980, 728, isStart: false)
        #expect(running.composerLift == 0 && running.art == .none)
    }

    @Test func theRibbonComesOncePerLaunch() {
        let ribbon = RibbonOnce()
        #expect(ribbon.art(for: .mark) == .mark, "a start too small for it doesn't use it up")
        #expect(ribbon.art(for: .none) == .none)
        #expect(ribbon.art(for: .ribbon) == .ribbon)
        #expect(ribbon.art(for: .ribbon) == .ribbon)
        ribbon.shown()
        #expect(ribbon.art(for: .ribbon) == .mark)
        #expect(ribbon.art(for: .none) == .none)
    }
}
