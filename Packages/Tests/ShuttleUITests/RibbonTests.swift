import AppKit
import SwiftUI
import Testing
@testable import ShuttleUI

/// A new session takes the whole place of another, as in the window: SwiftUI then lays it out before it is in there.
@MainActor
@Suite(.serialized) struct RibbonTests {
    @MainActor @Observable final class State {
        var isStart = false
        var reducesMotion = false
        var counts = true
        @ObservationIgnored let once = RibbonOnce()
    }

    private struct Harness: View {
        let state: State

        var body: some View {
            Group {
                if state.isStart { session } else { Color.white }
            }
            .environment(\._accessibilityReduceMotion, state.reducesMotion)
        }

        private var session: some View {
            SessionLayout(content: .none, isStart: true) {
                ScrollView { Color.clear }
                    .overlay {
                        SessionStart(place: .folder, folder: URL(fileURLWithPath: "/p/Shuttle"), agentName: "Agent",
                                     ribbon: state.once, counts: state.counts) {}
                    }
                    .fadesIn(true)
                    .fadesUnderTitle()
            } composer: {
                TextField("Message", text: .constant("")).frame(height: 130)
            } panel: {
                EmptyView()
            }
        }
    }

    /// macOS doesn't tell a test's process whether its windows can be seen.
    private final class Window: NSWindow {
        var isSeen = false
        override var occlusionState: NSWindow.OcclusionState { isSeen ? .visible : [] }
    }

    @MainActor private final class Desk {
        let state = State()
        let window: Window

        init(width: CGFloat = 980, height: CGFloat = 700, isOnScreen: Bool = true, reducesMotion: Bool = false) async {
            state.reducesMotion = reducesMotion
            window = Window(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.autorecalculatesKeyViewLoop = true
            let host = NSHostingView(rootView: Harness(state: state))
            host.sizingOptions = []
            window.contentView = host
            window.isSeen = isOnScreen
            window.orderFront(nil)
            await pause(300)
        }

        func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

        func ribbon(isWide: Bool = true) async -> RibbonLayerView? {
            for _ in 0..<100 {
                if let found = Self.ribbons(in: window.contentView!).first(where: { ($0.bounds.width > 200) == isWide }) {
                    return found
                }
                await pause(10)
            }
            return nil
        }

        private static func ribbons(in view: NSView) -> [RibbonLayerView] {
            (view as? RibbonLayerView).map { [$0] } ?? view.subviews.flatMap(ribbons)
        }

        func close() { window.close() }
    }

    /// Whether anything is drawn at the left and the right edge of what is on screen now, the animation included.
    private static func ends(of view: RibbonLayerView) throws -> (left: Bool, right: Bool) {
        let layer = try #require(view.layer)
        let (width, height) = (Int(view.bounds.width), Int(view.bounds.height))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        (layer.presentation() ?? layer).render(in: context)
        let pixels = try #require(context.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
        func isDrawn(atX x: Int) -> Bool { (0..<height).contains { pixels[($0 * width + x) * 4 + 3] > 128 } }
        return (isDrawn(atX: 2), isDrawn(atX: width - 3))
    }

    @Test func aNewSessionsRibbonDrawsItselfWithoutAResize() async throws {
        let desk = await Desk()
        defer { desk.close() }
        desk.state.counts = false
        var isHalfDrawn = false
        // Other suites can hold the main thread for longer than it takes to draw.
        for _ in 0..<6 where !isHalfDrawn {
            desk.state.isStart = false
            await desk.pause(100)
            desk.state.isStart = true
            let ribbon = try #require(await desk.ribbon())
            for _ in 0..<150 where try Self.ends(of: ribbon) != (true, true) {
                isHalfDrawn = try isHalfDrawn || Self.ends(of: ribbon) == (true, false)
                await desk.pause(10)
            }
            #expect(try Self.ends(of: ribbon) == (true, true))
        }
        #expect(isHalfDrawn, "it comes from the left")
    }

    /// As AppKit does for the order of the Tab key, when SwiftUI adds the view to what isn't in the window yet.
    @Test func aRibbonLaidOutBeforeItIsInTheWindowDrawsItself() async throws {
        let desk = await Desk()
        defer { desk.close() }
        let ribbon = RibbonLayerView(drawsItself: true)
        ribbon.frame = NSRect(x: 0, y: 0, width: 900, height: 200)
        ribbon.layoutSubtreeIfNeeded()
        desk.window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 980, height: 700))
        desk.window.contentView?.addSubview(ribbon)
        var isHalfDrawn = false
        for _ in 0..<40 where !isHalfDrawn {
            await desk.pause(20)
            isHalfDrawn = try Self.ends(of: ribbon) == (true, false)
        }
        #expect(isHalfDrawn, "it comes from the left")
    }

    @Test func aRibbonThatDrewToItsEndCounts() async throws {
        let desk = await Desk()
        defer { desk.close() }
        desk.state.isStart = true
        _ = try #require(await desk.ribbon())
        #expect(desk.state.once.art(for: .ribbon) == .ribbon)
        for _ in 0..<150 where desk.state.once.art(for: .ribbon) == .ribbon { await desk.pause(20) }
        #expect(desk.state.once.art(for: .ribbon) == .mark, "the next one is the small S")
        await desk.pause(100)
        #expect(await desk.ribbon() != nil, "its own session keeps it")
    }

    @Test func aRibbonCutShortPlaysAgain() async throws {
        let desk = await Desk()
        defer { desk.close() }
        desk.state.isStart = true
        _ = try #require(await desk.ribbon())
        await desk.pause(100)
        desk.state.isStart = false
        await desk.pause(1_800)
        #expect(desk.state.once.art(for: .ribbon) == .ribbon)
    }

    /// Its session is on the way out, and hidden if the next one takes long to load.
    @Test func aRibbonInASessionThatIsLeavingPlaysAgain() async throws {
        let desk = await Desk()
        defer { desk.close() }
        desk.state.isStart = true
        _ = try #require(await desk.ribbon())
        desk.state.counts = false
        await desk.pause(1_800)
        #expect(desk.state.once.art(for: .ribbon) == .ribbon)
    }

    @Test(arguments: [false, true]) func aRibbonNobodyCouldSeePlaysAgain(reducesMotion: Bool) async throws {
        let desk = await Desk(isOnScreen: false, reducesMotion: reducesMotion)
        defer { desk.close() }
        desk.state.isStart = true
        desk.window.contentView?.layoutSubtreeIfNeeded()
        _ = try #require(await desk.ribbon())
        await desk.pause(1_800)
        #expect(desk.state.once.art(for: .ribbon) == .ribbon)
    }

    @Test func withReduceMotionItCountsOnceItHasFadedIn() async throws {
        let desk = await Desk(reducesMotion: true)
        defer { desk.close() }
        desk.state.isStart = true
        let ribbon = try #require(await desk.ribbon())
        #expect(ribbon.drawnLayers.allSatisfy { $0.animation(forKey: "strokeEnd") == nil })
        for _ in 0..<100 where desk.state.once.art(for: .ribbon) == .ribbon { await desk.pause(20) }
        #expect(desk.state.once.art(for: .ribbon) == .mark)
    }

    // MARK: - The small S

    @Test func aClickOnTheSmallSPlaysTheRibbon() async throws {
        let desk = await Desk()
        defer { desk.close() }
        desk.state.once.shown()
        desk.state.isStart = true
        _ = try #require(await desk.ribbon(isWide: false))
        let view = try #require(desk.window.contentView)
        let texts = try await AccessibilityText.read(in: view) { $0.contains("Play the ribbon") }
        #expect(texts.contains("Play the ribbon"), "\(texts)")
        #expect(try await AccessibilityText.press("Play the ribbon", in: view))
        let ribbon = try #require(await desk.ribbon())
        #expect(ribbon.drawnLayers.allSatisfy { $0.animation(forKey: "strokeEnd") != nil })
        for _ in 0..<150 where try Self.ends(of: ribbon) != (true, true) { await desk.pause(20) }
        await desk.pause(500)
        #expect(await desk.ribbon() === ribbon, "it stays")
        #expect(desk.state.once.art(for: .ribbon) == .mark, "the next session has the small S again")
    }

    @Test func withoutRoomTheSmallSIsNoButton() async throws {
        let desk = await Desk(width: 600)
        defer { desk.close() }
        desk.state.isStart = true
        _ = try #require(await desk.ribbon(isWide: false))
        let texts = try await AccessibilityText.read(in: try #require(desk.window.contentView)) {
            $0.contains("What should we do in Shuttle?")
        }
        #expect(!texts.contains("Play the ribbon") && texts.contains("What should we do in Shuttle?"), "\(texts)")
    }
}
