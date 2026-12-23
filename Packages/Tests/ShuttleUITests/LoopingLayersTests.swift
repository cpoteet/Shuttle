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
        window.contentView = NSHostingView(rootView: ScrollView { view })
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

    @Test func loopsStartAgainInAWindowAndStandStillWhenAsked() async throws {
        let window = Self.window(PulseRingView())
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        let view = try #require(Self.looping(in: window.contentView))
        #expect(Self.loops(of: view).count == 3)
        view.isStill = true
        #expect(Self.loops(of: view).isEmpty)
        view.isStill = false

        let parent = try #require(view.superview)
        view.removeFromSuperview()
        for layer in view.drawnLayers { layer.removeAllAnimations() }
        parent.addSubview(view)
        #expect(Self.loops(of: view).count == 3)
    }
}
