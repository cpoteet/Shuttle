import CoreGraphics
import Testing
@testable import ShuttleUI

/// Time that only moves by `advance`; a cancelled sleep still returns, so a stale timer has to notice by itself.
@MainActor final class ManualClock {
    private var now: Duration = .zero
    private var sleepers: [(due: Duration, wake: CheckedContinuation<Void, Never>)] = []

    func sleep(_ duration: Duration) async {
        await withCheckedContinuation { sleepers.append((now + duration, $0)) }
    }

    func advance(by milliseconds: Int) async {
        await runTasks()
        now += .milliseconds(milliseconds)
        let due = sleepers.filter { $0.due <= now }
        sleepers.removeAll { $0.due <= now }
        due.forEach { $0.wake.resume() }
        await runTasks()
    }

    private func runTasks() async {
        for _ in 0..<10 { await Task.yield() }
    }
}

@MainActor
struct SubmenuHoverTests {
    private enum Side {
        case first
        case second
    }

    private static let right = CGRect(x: 258, y: -100, width: 320, height: 260)
    private static let left = CGRect(x: -206, y: -40, width: 200, height: 200)

    private let clock = ManualClock()
    private let hover: SubmenuHover<Side>

    init() {
        let clock = clock
        hover = SubmenuHover(sleep: { await clock.sleep($0) })
    }

    private func openFirst(submenu frame: CGRect = right, at point: CGPoint = CGPoint(x: 60, y: 15)) async {
        hover.entered(opening: .first)
        hover.moved(to: point)
        await clock.advance(by: 80)
        #expect(hover.side == .first)
        hover.submenuFrame = frame
    }

    /// Crosses the row at y 30 and the one at y 60, both on the way, in steps of 40 ms.
    private func cross(from start: CGPoint, step: CGVector, count: Int) async -> [Side?] {
        var seen: [Side?] = []
        var row = 0
        for index in 1...count {
            let point = CGPoint(x: start.x + step.dx * CGFloat(index), y: start.y + step.dy * CGFloat(index))
            if Int(point.y / 30) != row {
                row = Int(point.y / 30)
                hover.entered(opening: row == 1 ? nil : .second)
            }
            hover.moved(to: point)
            await clock.advance(by: 40)
            seen.append(hover.side)
        }
        #expect(row == 2)
        return seen
    }

    // MARK: - Opening

    @Test func aRowOpensItsSubmenuAfterTheDelay() async {
        hover.entered(opening: .first)
        await clock.advance(by: 79)
        #expect(hover.side == nil)
        await clock.advance(by: 1)
        #expect(hover.side == .first)
    }

    @Test func sweepingAcrossRowsOpensOnlyTheLast() async {
        hover.entered(opening: .first)
        await clock.advance(by: 60)
        hover.entered(opening: .second)
        await clock.advance(by: 60)
        #expect(hover.side == nil)
        await clock.advance(by: 20)
        #expect(hover.side == .second)
    }

    @Test func leavingBeforeTheDelayOpensNothing() async {
        hover.entered(opening: .first)
        await clock.advance(by: 40)
        hover.left()
        await clock.advance(by: 500)
        #expect(hover.side == nil)
    }

    // MARK: - On the way to the submenu

    @Test func movingTowardTheSubmenuKeepsItOpen() async {
        await openFirst()
        let seen = await cross(from: CGPoint(x: 60, y: 15), step: CGVector(dx: 10, dy: 4), count: 18)
        #expect(seen.allSatisfy { $0 == .first })
        hover.enteredSubmenu()
        await clock.advance(by: 500)
        #expect(hover.side == .first)
    }

    @Test func movingTowardASubmenuOnTheLeftKeepsItOpen() async {
        let start = CGPoint(x: 200, y: 15)
        await openFirst(submenu: Self.left, at: start)
        let seen = await cross(from: start, step: CGVector(dx: -10, dy: 4), count: 18)
        #expect(seen.allSatisfy { $0 == .first })
    }

    @Test func movingAwayFromTheSubmenuSwitches() async {
        let start = CGPoint(x: 200, y: 15)
        await openFirst(at: start)
        let seen = await cross(from: start, step: CGVector(dx: -10, dy: 4), count: 18)
        #expect(seen.last == .second)
    }

    @Test func movingPastTheSubmenusCornerSwitches() async {
        await openFirst(submenu: CGRect(x: 258, y: -100, width: 320, height: 120))
        let seen = await cross(from: CGPoint(x: 60, y: 15), step: CGVector(dx: 10, dy: 4), count: 18)
        #expect(seen.last == .second)
    }

    @Test func enteringTheSubmenuCancelsASwitch() async {
        await openFirst()
        hover.entered(opening: .second)
        await clock.advance(by: 199)
        hover.enteredSubmenu()
        await clock.advance(by: 500)
        #expect(hover.side == .first)
    }

    // MARK: - Resting

    @Test func restingOnAnotherRowSwitches() async {
        await openFirst()
        hover.entered(opening: .second)
        await clock.advance(by: 199)
        #expect(hover.side == .first)
        await clock.advance(by: 1)
        #expect(hover.side == .second)

        hover.entered(opening: nil)
        await clock.advance(by: 199)
        #expect(hover.side == .second)
        await clock.advance(by: 1)
        #expect(hover.side == nil)
    }

    @Test func theSamePointAgainIsRest() async {
        await openFirst()
        hover.entered(opening: .second)
        for _ in 0..<5 {
            hover.moved(to: CGPoint(x: 60, y: 45))
            await clock.advance(by: 50)
        }
        #expect(hover.side == .second)
    }

    @Test func movesUnderAPointAddUp() async {
        await openFirst()
        hover.entered(opening: .second)
        for index in 1...20 {
            hover.moved(to: CGPoint(x: 60 + 0.4 * CGFloat(index), y: 15))
            await clock.advance(by: 40)
        }
        #expect(hover.side == .first)
    }

    @Test func tremblingOnARowIsRest() async {
        await openFirst()
        hover.entered(opening: .second)
        for index in 0..<10 {
            hover.moved(to: CGPoint(x: index.isMultiple(of: 2) ? 60.5 : 60, y: 15))
            await clock.advance(by: 25)
        }
        #expect(hover.side == .second)
    }

    @Test func comingBackToTheOpenRowCancelsASwitch() async {
        await openFirst()
        hover.entered(opening: .second)
        await clock.advance(by: 100)
        hover.entered(opening: .first)
        await clock.advance(by: 500)
        #expect(hover.side == .first)
    }

    @Test func leavingTheMenuKeepsIt() async {
        await openFirst()
        hover.left()
        await clock.advance(by: 500)
        #expect(hover.side == .first)

        hover.entered(opening: .second)
        await clock.advance(by: 100)
        hover.left()
        await clock.advance(by: 500)
        #expect(hover.side == .first)
    }

    // MARK: - Clicks, keys and commands

    @Test func clickingAnOpenRowKeepsItOpen() async {
        await openFirst()
        hover.open(.first)
        #expect(hover.side == .first)
        await clock.advance(by: 500)
        #expect(hover.side == .first)
    }

    @Test func aClickOpensAtOnceAndDropsTheTimer() async {
        await openFirst()
        hover.entered(opening: nil)
        hover.open(.second)
        #expect(hover.side == .second)
        await clock.advance(by: 500)
        #expect(hover.side == .second)
    }

    @Test func aPointerThatHasNotMovedNeverClosesWhatACommandOpened() async {
        hover.open(.first)
        hover.entered(opening: nil)
        hover.moved(to: CGPoint(x: 60, y: 45))
        hover.moved(to: CGPoint(x: 60, y: 45.5))
        await clock.advance(by: 500)
        #expect(hover.side == .first)

        hover.moved(to: CGPoint(x: 59, y: 45))
        await clock.advance(by: 200)
        #expect(hover.side == nil)
    }

    @Test func closingTheMenuDropsAPendingOpen() async {
        hover.entered(opening: .first)
        await clock.advance(by: 40)
        hover.reset()
        await clock.advance(by: 500)
        #expect(hover.side == nil)

        await openFirst()
        hover.reset()
        #expect(hover.side == nil)
        hover.entered(opening: .first)
        await clock.advance(by: 80)
        #expect(hover.side == .first)
    }
}
