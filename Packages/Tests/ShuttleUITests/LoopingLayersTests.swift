import AppKit
import QuartzCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
struct LoopingLayersTests {
    private static func window(_ view: some View) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ScrollView { view }
            .environment(\._accessibilityReduceMotion, false))
        window.orderFront(nil)
        window.layoutIfNeeded()
        return window
    }

    private static func looping(in view: NSView?) -> LoopingLayerView? {
        guard let view else { return nil }
        return view as? LoopingLayerView ?? view.subviews.lazy.compactMap { looping(in: $0) }.first
    }

    private static func loops(of view: LoopingLayerView) -> [CAAnimation] {
        view.drawnLayers.compactMap { $0.animation(forKey: "loop") }
    }

    private static func arcColor(of view: LoopingLayerView) throws -> NSColor {
        let color = try #require(view.drawnLayers.last?.strokeColor.flatMap { NSColor(cgColor: $0) })
        return try #require(color.usingColorSpace(.sRGB))
    }

    @Test func theSpinnerTurnsClockwise() async throws {
        let window = Self.window(ActivitySpinner())
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        let view = try #require(Self.looping(in: window.contentView))
        let turn = try #require(Self.loops(of: view).first as? CABasicAnimation)
        let angle = try #require(turn.toValue as? CGFloat)
        // A positive angle is clockwise only where y grows downward.
        #expect(try #require(view.layer).contentsAreFlipped() == (angle > 0))
        #expect(turn.repeatCount == .infinity)
    }

    @Test func theSpinnerHasTheAccentsColor() async throws {
        let window = Self.window(ActivitySpinner())
        window.appearance = NSAppearance(named: .aqua)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        let view = try #require(Self.looping(in: window.contentView))
        #expect(try Self.arcColor(of: view).redComponent < 0.5)
    }

    // MARK: - The weaving threads

    @MainActor @Observable final class Agent {
        var isWaiting = false
    }

    private struct Weave: View {
        let agent: Agent

        var body: some View { WeaveView(.pill, isResting: agent.isWaiting) }
    }

    private static func weave(_ view: some View) async throws -> (window: NSWindow, view: WeaveLayerView) {
        let window = window(view)
        try await Task.sleep(for: .milliseconds(200))
        return (window, try #require(looping(in: window.contentView) as? WeaveLayerView))
    }

    private static func lines(of view: WeaveLayerView) -> [CGRect] {
        view.drawnLayers.compactMap { $0.path?.boundingBoxOfPath }
    }

    private static func expectOppositeNeighbors(_ view: WeaveLayerView, count: Int, period: CGFloat) throws {
        let ways = try loops(of: view).map { loop in
            let move = try #require(loop as? CABasicAnimation)
            #expect(move.keyPath == "transform.translation.x" && move.repeatCount == .infinity)
            return try #require(move.toValue as? CGFloat) - (try #require(move.fromValue as? CGFloat))
        }
        #expect(ways.count == count)
        #expect(ways.allSatisfy { abs($0) == period })
        #expect(zip(ways, ways.dropFirst()).allSatisfy { $0 * $1 < 0 }, "\(ways)")
    }

    @Test func fiveThreadsWeaveInThePillAndTwoInTheSidebar() async throws {
        let pill = try await Self.weave(WeaveView(.pill))
        defer { pill.window.close() }
        try Self.expectOppositeNeighbors(pill.view, count: 5, period: 24)
        #expect(pill.view.frame.size == CGSize(width: 38, height: 18))
        #expect(Self.lines(of: pill.view).allSatisfy { $0.minX <= -24 && $0.maxX >= 38 + 24 })

        let icon = try await Self.weave(StatusIcon(look: StatusLook(.working)))
        defer { icon.window.close() }
        try Self.expectOppositeNeighbors(icon.view, count: 2, period: 14)
        #expect(icon.view.frame.size == CGSize(width: 14, height: 14))
    }

    @Test func restingThreadsLieFlat() async throws {
        let (window, view) = try await Self.weave(WeaveView(.pill, isResting: true))
        defer { window.close() }
        #expect(Self.loops(of: view).isEmpty)
        let lines = Self.lines(of: view)
        #expect(lines.count == 5 && lines.allSatisfy { $0.height < 0.01 }, "\(lines)")
        #expect(Set(lines.map(\.midY)).count == 5)
    }

    @Test func threadsRestWhileTheAgentWaitsAndWeaveAgainAfter() async throws {
        let agent = Agent()
        let (window, view) = try await Self.weave(Weave(agent: agent))
        defer { window.close() }
        #expect(Self.loops(of: view).count == 5)
        agent.isWaiting = true
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.loops(of: view).isEmpty)
        #expect(Self.lines(of: view).allSatisfy { $0.height < 0.01 })
        agent.isWaiting = false
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.loops(of: view).count == 5)
        #expect(Self.lines(of: view).allSatisfy { $0.height > 5 })
    }

    @Test func reduceMotionShowsThemWovenButStill() async throws {
        let (window, view) = try await Self.weave(WeaveView(.pill))
        defer { window.close() }
        view.isStill = true
        #expect(Self.loops(of: view).isEmpty)
        let lines = Self.lines(of: view)
        #expect(lines.count == 5 && lines.allSatisfy { $0.height > 5 }, "\(lines)")
        view.isResting = true
        #expect(Self.lines(of: view).allSatisfy { $0.height < 0.01 })
        #expect(view.drawnLayers.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
    }

    @Test func loopsStartAgainInAWindow() async throws {
        let (window, view) = try await Self.weave(WeaveView(.pill))
        defer { window.close() }
        let parent = try #require(view.superview)
        view.removeFromSuperview()
        for layer in view.drawnLayers { layer.removeAllAnimations() }
        parent.addSubview(view)
        #expect(Self.loops(of: view).count == 5)
    }

    // MARK: - The ribbon

    /// Never waits, since what it looks at is over in a second.
    private static func ribbon(_ view: some View) throws -> (window: NSWindow, view: RibbonLayerView) {
        let window = window(view.frame(width: 100, height: 60))
        let ribbon = try #require(looping(in: window.contentView) as? RibbonLayerView)
        ribbon.layoutSubtreeIfNeeded()
        return (window, ribbon)
    }

    @Test func theRibbonDrawsItselfAndTheMarkDoesNot() throws {
        let ribbon = try Self.ribbon(RibbonView(isLeaving: false))
        defer { ribbon.window.close() }
        #expect(ribbon.view.drawnLayers.count == 5)
        #expect(ribbon.view.drawnLayers.allSatisfy { $0.animation(forKey: "strokeEnd") != nil })
        #expect(Self.loops(of: ribbon.view).isEmpty)
        let boxes = ribbon.view.drawnLayers.compactMap { $0.path?.boundingBoxOfPath }
        #expect(boxes.count == 5 && boxes.allSatisfy { $0.minX < 0 && $0.maxX > 100 }, "it reaches both edges")

        ribbon.view.isLeaving = true
        #expect(ribbon.view.drawnLayers.allSatisfy { $0.strokeStart == 1 && $0.animation(forKey: "strokeStart") != nil })

        let mark = try Self.ribbon(RibbonView(isMark: true, isLeaving: false))
        defer { mark.window.close() }
        #expect(mark.view.drawnLayers.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
    }

    @Test func aStatusOtherThanWorkingStandsStill() async throws {
        let window = Self.window(StatusIcon(look: StatusLook(.approval)))
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(Self.looping(in: window.contentView) == nil)
    }
}
