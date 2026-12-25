import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct SessionLayoutTests {
    private struct Frames: PreferenceKey {
        static let defaultValue: [String: CGRect] = [:]
        static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
            value.merge(nextValue()) { $1 }
        }
    }

    private final class Seen { var frames: [String: CGRect] = [:] }

    private struct Part: View {
        let name: String

        var body: some View {
            Color.gray.background(GeometryReader { proxy in
                Color.clear.preference(key: Frames.self, value: [name: proxy.frame(in: .named("window"))])
            })
        }
    }

    /// 50 ms after the layout first showed or, with `next`, after its content changed.
    private static func frames(width: CGFloat, height: CGFloat = 520, content: PanelContent = .activity,
                               then next: PanelContent? = nil, isStart: Bool = false,
                               thenStarts: Bool = false) async -> [String: CGRect] {
        let seen = Seen()
        let host = NSHostingView(rootView: layout(content, seen, isStart: isStart))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(50))
        guard next != nil || thenStarts else { return seen.frames }
        host.rootView = layout(next ?? content, seen, isStart: isStart && !thenStarts)
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(50))
        return seen.frames
    }

    private static func layout(_ content: PanelContent, _ seen: Seen, isStart: Bool = false) -> some View {
        SessionLayout(content: content, isStart: isStart) {
            Part(name: "thread")
        } composer: {
            Part(name: "composer").frame(height: 130)
        } panel: {
            Part(name: "panel")
        }
        .coordinateSpace(.named("window"))
        .onPreferenceChange(Frames.self) { frames in MainActor.assumeIsolated { seen.frames = frames } }
    }

    @Test func aDetailTakesHalfWithinItsLimits() {
        #expect(PanelWidth.detail(available: 700) == 420)
        #expect(PanelWidth.detail(available: 1000) == 500)
        #expect(PanelWidth.detail(available: 1600) == 720)
        #expect(PanelWidth.detail(available: 1001) == 500)
    }

    @Test func placementFollowsTheWidth() {
        #expect(PanelPlacement(content: .activity, available: 732) == .docked)
        #expect(PanelPlacement(content: .activity, available: 731) == .overThread)
        #expect(PanelPlacement(content: .detail, available: 840) == .docked)
        #expect(PanelPlacement(content: .detail, available: 839) == .overThread)
        #expect(PanelPlacement(content: .none, available: 731) == .hidden)
        #expect(PanelPlacement(content: .none, available: 1200) == .hidden)
    }

    @Test func aDockedPanelSitsBesideTheThreadAndTheComposer() async throws {
        let frames = await Self.frames(width: 1000)
        #expect(frames["panel"] == CGRect(x: 688, y: 0, width: 312, height: 520))
        #expect(frames["thread"]?.maxX == 688 && frames["composer"]?.maxX == 688)
    }

    @Test func aDockedDetailSitsBesideTheThreadAndTheComposer() async throws {
        let frames = await Self.frames(width: 1000, content: .detail)
        #expect(frames["panel"] == CGRect(x: 500, y: 0, width: 500, height: 520))
        #expect(frames["thread"]?.maxX == 500 && frames["composer"]?.maxX == 500)
    }

    @Test(arguments: [(500.0, PanelContent.activity, 312.0), (731, .activity, 312), (500, .detail, 420),
                      (700, .detail, 420), (839, .detail, 420)])
    func aNarrowPanelCoversTheThreadOnly(width: CGFloat, content: PanelContent, panelWidth: CGFloat) async throws {
        for isStart in [false, true] {
            try await expectThePanelOverTheThread(width, content, panelWidth, isStart: isStart)
        }
    }

    private func expectThePanelOverTheThread(_ width: CGFloat, _ content: PanelContent, _ panelWidth: CGFloat,
                                             isStart: Bool) async throws {
        let frames = await Self.frames(width: width, content: content, isStart: isStart)
        let thread = try #require(frames["thread"])
        let composer = try #require(frames["composer"])
        let panel = try #require(frames["panel"])
        #expect(panel == CGRect(x: width - panelWidth, y: 0, width: panelWidth, height: thread.height))
        #expect(!panel.intersects(composer))
        #expect(thread.width == width && composer.width == width)
        #expect(composer.maxY == 520)
    }

    @Test func aNewSessionsComposerIsLiftedUntilItStarts() async throws {
        let lifted = await Self.frames(width: 1000, height: 728, content: .none, isStart: true)
        let composer = try #require(lifted["composer"])
        #expect(composer.minY > 250 && composer.maxY < 500, "\(composer)")
        #expect(lifted["thread"]?.maxY == 598, "the thread keeps its place")
        let started = await Self.frames(width: 1000, height: 728, content: .none, isStart: true, thenStarts: true)
        #expect(started["composer"]?.maxY == 728)
    }

    private nonisolated static let changes: [(CGFloat, PanelContent, PanelContent)] = [
        (1000, .none, .activity), (1000, .none, .detail), (1000, .activity, .detail), (1000, .detail, .activity),
        (500, .none, .activity), (1000, .activity, .none), (500, .detail, .none),
    ]

    /// The move that follows shifts what is drawn, never these frames.
    @Test(arguments: changes) func layoutIsFinalAtOnce(width: CGFloat, from: PanelContent, to: PanelContent) async {
        var expected = await Self.frames(width: width, content: to)
        var frames = await Self.frames(width: width, content: from, then: to)
        if to == .none { frames["panel"] = nil; expected["panel"] = nil }
        #expect(frames == expected)
    }

    @Test func aHiddenPanelLeavesTheWholeWidth() async throws {
        let frames = await Self.frames(width: 500, content: .none)
        #expect(frames["panel"] == nil)
        #expect(frames["thread"]?.width == 500)
    }
}
