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

    private static func frames(width: CGFloat, height: CGFloat = 520, panel: Bool = true) async -> [String: CGRect] {
        let seen = Seen()
        let layout = SessionLayout(isPanelShown: panel) {
            Part(name: "thread")
        } composer: {
            Part(name: "composer").frame(height: 130)
        } panel: {
            Part(name: "panel").frame(width: ActivityPanel.width).frame(maxHeight: .infinity)
        }
        .coordinateSpace(.named("window"))
        .onPreferenceChange(Frames.self) { frames in MainActor.assumeIsolated { seen.frames = frames } }
        let host = NSHostingView(rootView: layout)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(50))
        return seen.frames
    }

    @Test func placementFollowsTheWidth() {
        #expect(PanelPlacement(isShown: true, width: 732) == .docked)
        #expect(PanelPlacement(isShown: true, width: 731) == .overThread)
        #expect(PanelPlacement(isShown: false, width: 731) == .hidden)
        #expect(PanelPlacement(isShown: false, width: 1200) == .hidden)
    }

    @Test func aDockedPanelSitsBesideTheThreadAndTheComposer() async throws {
        let frames = await Self.frames(width: 1000)
        #expect(frames["panel"] == CGRect(x: 688, y: 0, width: 312, height: 520))
        #expect(frames["thread"]?.maxX == 688 && frames["composer"]?.maxX == 688)
    }

    @Test(arguments: [500.0, 731.0]) func aNarrowPanelCoversTheThreadOnly(width: CGFloat) async throws {
        let frames = await Self.frames(width: width)
        let thread = try #require(frames["thread"])
        let composer = try #require(frames["composer"])
        let panel = try #require(frames["panel"])
        #expect(panel == CGRect(x: width - 312, y: 0, width: 312, height: thread.height))
        #expect(!panel.intersects(composer))
        #expect(thread.width == width && composer.width == width)
        #expect(composer.maxY == 520)
    }

    @Test func aHiddenPanelLeavesTheWholeWidth() async throws {
        let frames = await Self.frames(width: 500, panel: false)
        #expect(frames["panel"] == nil)
        #expect(frames["thread"]?.width == 500)
    }
}
