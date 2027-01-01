import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

// See docs/notes/implementation-notes.md#into-the-message-box
@MainActor
@Suite(.serialized) struct ArrivalTests {
    @Test func theRibbonPlaysAgainOnlyWhenAsked() {
        let ribbon = RibbonOnce()
        #expect(ribbon.art(for: .ribbon) == .ribbon)
        ribbon.shown()
        #expect(ribbon.art(for: .ribbon) == .mark)
        ribbon.playAgain()
        #expect(ribbon.art(for: .ribbon) == .ribbon)
    }

    // MARK: - The colors around the box

    @MainActor @Observable final class State {
        var isArriving = false
        var reducesMotion = false
    }

    private struct Ring: View {
        let state: State

        var body: some View {
            Color.clear.frame(width: 680, height: 52)
                .arrivalRing(plays: state.isArriving)
                .environment(\._accessibilityReduceMotion, state.reducesMotion)
        }
    }

    private static func window(_ view: some View, height: CGFloat = 700) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: height), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private static func all<Found: NSView>(_ type: Found.Type, in view: NSView?) -> [Found] {
        guard let view else { return [] }
        return (view as? Found).map { [$0] } ?? [] + view.subviews.flatMap { all(type, in: $0) }
    }

    private static func settle(_ milliseconds: Int = 100) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    private static func rgb(_ color: CGColor?) -> [Int] {
        (color?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components ?? [])
            .prefix(3).map { Int(($0 * 255).rounded()) }
    }

    @Test func fiveColorsRunOnceAndAreGone() async throws {
        let state = State()
        let window = Self.window(Ring(state: state))
        defer { window.close() }
        await Self.settle()
        #expect(Self.all(ArrivalRingView.self, in: window.contentView).isEmpty)
        state.isArriving = true
        await Self.settle()
        let ring = try #require(Self.all(ArrivalRingView.self, in: window.contentView).first)
        let stripes = ring.drawnLayers
        #expect(stripes.count == 5)
        #expect(stripes.allSatisfy { $0.animation(forKey: ArrivalRingView.runKey) != nil && $0.opacity == 0 })
        window.appearance = NSAppearance(named: .aqua)
        await Self.settle()
        #expect(Self.rgb(stripes[0].strokeColor) == [0xD9, 0x26, 0x3E] && Self.rgb(stripes[4].strokeColor) == [0x1B, 0x3A, 0x57])
        #expect(ring.hitTest(NSPoint(x: 10, y: 10)) == nil)
        state.isArriving = false
        await Self.settle()
        #expect(Self.all(ArrivalRingView.self, in: window.contentView).isEmpty)
    }

    @Test func withReduceMotionNothingRuns() async {
        let state = State()
        state.reducesMotion = true
        state.isArriving = true
        let window = Self.window(Ring(state: state))
        defer { window.close() }
        await Self.settle()
        #expect(Self.all(ArrivalRingView.self, in: window.contentView).isEmpty)
    }

    // MARK: - The box

    private struct Start: View {
        let state: State
        let drafts: ComposerDrafts
        let controller: SessionController

        var body: some View {
            SessionLayout(content: .none, isStart: true, isArriving: state.isArriving) {
                Color.clear
            } composer: {
                if state.isArriving {
                    MessageBox(controller: controller, catalog: .empty,
                               intake: AttachmentIntake(store: FileManager.default.temporaryDirectory),
                               drafts: drafts, draftKey: "a", onRoute: { _ in }, onExtraFolder: { _ in }) {
                        ComposerBar(folderName: "Shuttle", modeName: "Manual", modelName: "Model")
                    }
                }
            } panel: {
                EmptyView()
            }
            .environment(\._accessibilityReduceMotion, state.reducesMotion)
        }
    }

    @Test(arguments: [false, true])
    func theBoxTakesTypingBeforeItShows(reducesMotion: Bool) async throws {
        let (state, drafts) = (State(), ComposerDrafts())
        state.reducesMotion = reducesMotion
        let controller = SessionController(engine: SetupFakeEngine("one", name: "One", .ready),
                                           request: SessionRequest(folder: FileManager.default.temporaryDirectory))
        let window = Self.window(Start(state: state, drafts: drafts, controller: controller))
        defer { window.close() }
        await Self.settle()
        state.isArriving = true
        for _ in 0..<20 where !(window.firstResponder is NSTextView) { await Self.settle(10) }
        let text = try #require(window.firstResponder as? NSTextView)
        for letter in "hello" {
            text.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0))
            await Self.settle(5)
        }
        #expect(drafts.draft(for: "a").text == "hello")
        await Self.settle(Int(Arrival.end * 1000))
        #expect(window.firstResponder === text && text.string == "hello")
        state.isArriving = true
        #expect(drafts.draft(for: "a").text == "hello")
    }

    @Test func itAllFitsIntoAboutTwoSeconds() {
        #expect(Arrival.begin <= 0.8 && Arrival.end < 3)
        #expect(Arrival.boxDelay < Arrival.ringDelay && Arrival.check + Arrival.fold >= Arrival.begin)
    }
}
