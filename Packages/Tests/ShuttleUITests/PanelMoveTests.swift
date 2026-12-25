import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
@Suite struct PanelMoveTests {
    @MainActor @Observable final class State {
        var content = PanelContent.none
        var moves = true
        var reducesMotion = false
        @ObservationIgnored let thread = NSView()
        @ObservationIgnored let panel = NSView()
        @ObservationIgnored var panelTexts: [PanelContent] = []
        @ObservationIgnored var threadWidths: [CGFloat] = []
    }

    private struct Marker: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    private struct PanelContents: View {
        let content: PanelContent
        let state: State

        var body: some View {
            let _ = state.panelTexts.append(content)
            Marker(view: state.panel)
        }
    }

    private struct Harness: View {
        let state: State

        var body: some View {
            SessionLayout(content: state.content, moves: state.moves) {
                Marker(view: state.thread)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { state.threadWidths.append($0) }
            } composer: {
                Color.gray.frame(height: 60)
            } panel: {
                PanelContents(content: state.content, state: state)
            }
            .environment(\._accessibilityReduceMotion, state.reducesMotion)
        }
    }

    @MainActor private final class Desk {
        let state = State()
        let window: NSWindow

        init(width: CGFloat, content: PanelContent = .none, reducesMotion: Bool = false, waits: Bool = true) async {
            state.content = content
            state.reducesMotion = reducesMotion
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: Harness(state: state))
            host.sizingOptions = []
            window.contentView = host
            window.orderFront(nil)
            if waits { await pause(200) }
        }

        /// Where the thread and the panel are drawn, not where they are laid out; nil without a panel.
        var threadX: CGFloat { state.thread.convert(NSPoint.zero, to: nil).x }
        var panelX: CGFloat? {
            state.panel.window == nil ? nil : state.panel.convert(NSPoint.zero, to: nil).x
        }

        func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

        /// Changes the content until a frame between the two ends was seen: other suites can hold the main thread for
        /// longer than a whole move.
        func moves(from: PanelContent, to: PanelContent, isBetween: ((thread: CGFloat, panel: CGFloat?)) -> Bool) async
            -> [(thread: CGFloat, panel: CGFloat?)] {
            var seen: [(thread: CGFloat, panel: CGFloat?)] = []
            for _ in 0..<8 where !seen.contains(where: isBetween) {
                state.content = from
                await rests(panel: from != .none)
                state.threadWidths = []
                state.panelTexts = []
                state.content = to
                seen = await places(for: 500)
            }
            await rests(panel: to != .none)
            return seen
        }

        /// Waits for the end of a move, up to 5 s.
        func rests(panel isShown: Bool) async {
            for _ in 0..<100 {
                await pause(50)
                let (thread, panel) = (threadX, panelX)
                await pause(100)
                if (panel != nil) == isShown, (threadX, panelX) == (thread, panel) { return }
            }
        }

        func places(for milliseconds: Int) async -> [(thread: CGFloat, panel: CGFloat?)] {
            let end = ContinuousClock.now + .milliseconds(milliseconds)
            var seen: [(thread: CGFloat, panel: CGFloat?)] = []
            while ContinuousClock.now < end {
                await pause(5)
                seen.append((threadX, panelX))
            }
            return seen
        }

        func close() { window.orderOut(nil) }
    }

    private static func move(_ from: PanelPlacement, _ to: PanelPlacement, panelWidth: CGFloat,
                             oldWidth: CGFloat? = nil, available: CGFloat = 1600) -> PanelMove {
        PanelMove(from: from, to: to, panelWidth: panelWidth, oldWidth: oldWidth, available: available)
    }

    @Test func aMoveStartsWhereThingsWere() {
        let opening = Self.move(.hidden, .docked, panelWidth: 312)
        #expect(opening.panelOffset == 312 && opening.threadShift == 156)
        #expect(Self.move(.docked, .hidden, panelWidth: 312).threadShift == -156)
        for from in [PanelPlacement.hidden, .docked, .overThread] {
            #expect(Self.move(from, .overThread, panelWidth: 420).threadShift == 0)
        }
        let wider = Self.move(.docked, .docked, panelWidth: 500, oldWidth: 312)
        #expect(wider.panelOffset == 0 && wider.threadShift == 94)
        #expect(Self.move(.overThread, .hidden, panelWidth: 312).threadShift == 0)
    }

    /// Its text wraps wider or narrower there, so half the panel's width would put it under the sidebar.
    @Test func aThreadBelowItsFullWidthKeepsItsLeftEdge() {
        #expect(Self.move(.hidden, .docked, panelWidth: 492, available: 984).threadShift == 128)
        #expect(Self.move(.docked, .hidden, panelWidth: 492, available: 984).threadShift == -128)
        #expect(Self.move(.docked, .docked, panelWidth: 312, oldWidth: 492, available: 984).threadShift == 0)
    }

    @Test func aPanelSlidesInAndTheThreadGoesWithIt() async throws {
        let desk = await Desk(width: 1000)
        defer { desk.close() }
        let seen = await desk.moves(from: .none, to: .activity) {
            $0.thread > 1 && $0.thread < 155 && $0.panel.map { $0 > 690 && $0 < 998 } ?? false
        }
        let panels = seen.compactMap(\.panel)
        #expect(panels.contains { $0 > 690 && $0 < 998 }, "\(panels)")
        #expect(seen.contains { $0.thread > 1 && $0.thread < 155 }, "\(seen.map(\.thread))")
        #expect(panels == panels.sorted(by: >))
        #expect(desk.panelX == 688 && desk.threadX == 0, "\(String(describing: desk.panelX)), \(desk.threadX)")
        #expect(desk.state.threadWidths == [688], "one layout, not one a frame")
    }

    @Test func overANarrowThreadOnlyThePanelMoves() async {
        let desk = await Desk(width: 640)
        defer { desk.close() }
        let seen = await desk.moves(from: .none, to: .activity) { $0.panel.map { $0 > 330 && $0 < 638 } ?? false }
        #expect(seen.compactMap(\.panel).contains { $0 > 330 && $0 < 638 })
        #expect(seen.allSatisfy { $0.thread == 0 })
        #expect(desk.panelX == 328 && desk.state.threadWidths.isEmpty)
    }

    @Test func aPanelSlidesOutAsItWas() async {
        let desk = await Desk(width: 1000, content: .detail)
        defer { desk.close() }
        let seen = await desk.moves(from: .detail, to: .none) { $0.panel.map { $0 > 502 && $0 < 998 } ?? false }
        #expect(seen.compactMap(\.panel).contains { $0 > 502 && $0 < 998 })
        #expect(desk.panelX == nil && desk.threadX == 0)
        #expect(desk.state.panelTexts.allSatisfy { $0 == .detail })
    }

    @Test func aCloseDuringTheSlideEndsClosed() async throws {
        let desk = await Desk(width: 1000)
        defer { desk.close() }
        desk.state.content = .activity
        for _ in 0..<200 where desk.panelX ?? 1000 > 900 { await desk.pause(5) }
        let left = try #require(desk.panelX)
        desk.state.content = .none
        let panels = await desk.places(for: 100).compactMap(\.panel)
        #expect(panels.allSatisfy { $0 > left - 60 }, "\(left), then \(panels)")
        await desk.rests(panel: false)
        #expect(desk.panelX == nil && desk.threadX == 0)
        #expect(desk.state.threadWidths == [1000, 688, 1000])
    }

    @Test func aWiderPanelComesFromWhereTheOldOneWas() async throws {
        let desk = await Desk(width: 1440, content: .activity)
        defer { desk.close() }
        var left: CGFloat = 0
        for _ in 0..<8 where left < 1_160 || left > 1_430 {
            desk.state.content = .activity
            await desk.rests(panel: true)
            desk.state.content = .none
            for _ in 0..<100 where desk.panelX.map({ $0 < 1_250 }) ?? false { await desk.pause(5) }
            left = desk.panelX ?? 0
        }
        desk.state.content = .detail
        desk.window.contentView?.layoutSubtreeIfNeeded()
        let next = try #require(desk.panelX)
        #expect(abs(next - left) < 40, "from \(left) to \(next)")
        await desk.rests(panel: true)
        #expect(desk.panelX == 720)
    }

    @Test(arguments: [2, 3, 6, 7]) func quickTogglesEndWhereTheLastOneSays(times: Int) async {
        let desk = await Desk(width: 1000)
        defer { desk.close() }
        for index in 0..<times {
            desk.state.content = index % 2 == 0 ? .activity : .none
            await desk.pause(60)
        }
        await desk.rests(panel: times % 2 == 1)
        #expect(desk.panelX == (times % 2 == 0 ? nil : 688))
        #expect(desk.threadX == 0)
    }

    @Test func aResizeMovesNothing() async {
        let desk = await Desk(width: 1200, content: .detail)
        defer { desk.close() }
        for width in [1000, 700, 1400] as [CGFloat] {
            desk.window.setContentSize(NSSize(width: width, height: 400))
            desk.window.contentView?.layoutSubtreeIfNeeded()
            let seen = await desk.places(for: 150)
            #expect(seen.allSatisfy { $0.panel == width - PanelWidth.detail(available: width) && $0.thread == 0 },
                    "\(width): \(seen)")
        }
    }

    @Test func goingBetweenActivityAndADetailSlidesNoPanel() async {
        let desk = await Desk(width: 1000, content: .activity)
        defer { desk.close() }
        desk.state.content = .detail
        let seen = await desk.places(for: 500)
        #expect(seen.dropFirst(2).allSatisfy { $0.panel == 500 }, "\(seen)")
        await desk.rests(panel: true)
        #expect(desk.threadX == 0)
    }

    @Test func withoutMovesEverythingIsInPlaceAtOnce() async {
        let desk = await Desk(width: 1000, content: .activity)
        defer { desk.close() }
        desk.state.moves = false
        desk.state.content = .none
        let seen = await desk.places(for: 150)
        #expect(seen.last?.panel == nil && seen.allSatisfy { $0.thread == 0 || $0.thread == -156 })
        #expect(seen.dropFirst(2).allSatisfy { $0.panel == nil && $0.thread == 0 }, "\(seen)")
    }

    @Test func withReduceMotionNothingMoves() async {
        let desk = await Desk(width: 1000, reducesMotion: true)
        defer { desk.close() }
        desk.state.content = .activity
        let opening = await desk.places(for: 400)
        #expect(opening.allSatisfy { ($0.panel ?? 688) == 688 && $0.thread == 0 }, "\(opening)")
        desk.state.content = .none
        let closing = await desk.places(for: 500)
        #expect(closing.allSatisfy { ($0.panel ?? 688) == 688 && $0.thread == 0 }, "\(closing)")
        await desk.rests(panel: false)
        #expect(desk.panelX == nil)
    }

    @Test func aPanelOpenedBeforeTheFirstLayoutShows() async {
        let desk = await Desk(width: 1000, waits: false)
        defer { desk.close() }
        desk.state.content = .activity
        for _ in 0..<100 where desk.panelX != 688 || desk.threadX != 0 { await desk.pause(50) }
        #expect(desk.panelX == 688 && desk.threadX == 0, "\(String(describing: desk.panelX)), \(desk.threadX)")
    }

    @Test func aClosingDetailKeepsWhatItShowed() async throws {
        let details = PanelDetails()
        details.show(.file(FileChange(path: "/p/Kept.swift", isNewFile: false, hunks: []),
                           folder: URL(fileURLWithPath: "/p")))
        let host = NSHostingView(rootView: DetailPanel(details: details, currentTask: { _ in nil },
                                                       loadTranscript: { _ in nil }, onClose: {}))
        host.frame = CGRect(x: 0, y: 0, width: 480, height: 400)
        #expect(try await AccessibilityText.read(in: host).contains("Kept.swift"))
        details.closeAll()
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await AccessibilityText.read(in: host).contains("Kept.swift"))
    }

    @Test(arguments: [true, false]) func aThreadFadesInOnlyAfterASwitch(isSwitch: Bool) async throws {
        let host = NSHostingView(rootView: Color(.sRGB, red: 1, green: 0, blue: 0).fadesIn(isSwitch).background(.white))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        var greens: [Int] = []
        let end = ContinuousClock.now + .milliseconds(500)
        while ContinuousClock.now < end || (greens.last != 0 && greens.count < 600) {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            var pixel = [0, 0, 0, 0]
            bitmap.getPixel(&pixel, atX: 20, y: 20)
            greens.append(pixel[1])
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(greens.last == 0)
        #expect(greens.contains { $0 > 5 } == isSwitch, "\(greens)")
    }
}
