import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@MainActor
@Suite struct SendFlightTests {
    private static let box = CGRect(x: 160, y: 600, width: 560, height: 20)
    private static let bubble = CGRect(x: 640, y: 300, width: 120, height: 38)

    private static func until(_ condition: () -> Bool) async {
        for _ in 0..<150 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func shortTextFlies() {
        func flies(_ text: String = "Go", attachments: Int = 0, height: CGFloat = 20, reduceMotion: Bool = false) -> Bool {
            SendFlight.flies(text: text, attachments: attachments, height: height, reduceMotion: reduceMotion)
        }
        #expect(flies())
        #expect(flies(height: 140))
        #expect(!flies(attachments: 1))
        #expect(!flies(height: 141))
        #expect(!flies(""))
        #expect(!flies(reduceMotion: true))
    }

    @Test func aFlightWithoutATargetGivesUp() async {
        let flight = SendFlight()
        let id = UUID()
        flight.leave("Go", from: Self.box)
        #expect(flight.waiting == SendFlight.Waiting(text: "Go", from: Self.box), "its text never leaves the screen")
        #expect(flight.isUnderWay, "the box keeps its placeholder back")
        flight.arrive(id)
        #expect(flight.hidden == id && flight.inAir == nil && flight.waiting != nil)
        await Self.until { flight.hidden == nil }
        #expect(flight.hidden == nil && flight.waiting == nil && !flight.isUnderWay)
    }

    @Test func aMessageIsHiddenOnlyWhileItsCopyFlies() async throws {
        let flight = SendFlight()
        let id = UUID()
        flight.leave("Go", from: Self.box)
        flight.arrive(id)
        flight.land(at: Self.bubble)
        #expect(flight.inAir == SendFlight.Air(id: id, text: "Go", from: Self.box, to: Self.bubble))
        try await Task.sleep(for: .milliseconds(200))
        #expect(flight.hidden == id, "its patience is over, but it has its target")
        let scrolled = Self.bubble.offsetBy(dx: 0, dy: -40)
        flight.land(at: scrolled)
        #expect(flight.inAir?.to == scrolled, "it aims at where the bubble goes")
        await Self.until { flight.hidden == nil }
        #expect(flight.hidden == nil && flight.inAir == nil)
        flight.land(at: Self.bubble)
        #expect(flight.inAir == nil)
    }

    @Test func aSecondSendEndsTheFirst() async throws {
        let flight = SendFlight()
        let (first, second) = (UUID(), UUID())
        flight.leave("One", from: Self.box)
        flight.arrive(first)
        flight.land(at: Self.bubble)
        try await Task.sleep(for: .milliseconds(100))
        flight.leave("Two", from: Self.box)
        #expect(flight.hidden == nil && flight.inAir == nil)
        flight.arrive(second)
        #expect(flight.hidden == second)
        flight.land(at: Self.bubble)
        try await Task.sleep(for: .milliseconds(350))
        #expect(flight.hidden == second && flight.inAir?.text == "Two", "the first one's end is not the second's")
    }

    @Test func anotherSessionEndsTheFlight() {
        let flight = SendFlight()
        flight.leave("Go", from: Self.box)
        flight.arrive(UUID())
        flight.land(at: Self.bubble)
        flight.end()
        #expect(flight.hidden == nil && flight.inAir == nil)
    }

    @Test func whatDoesNotFlyRisesInPlace() async {
        let flight = SendFlight()
        let id = UUID()
        flight.arrive(id)
        #expect(flight.rising == id && flight.hidden == nil && flight.inAir == nil)
        await Self.until { flight.rising == nil }
        #expect(flight.rising == nil)
    }

    // MARK: - In a session

    private struct Session: View {
        let controller: SessionController
        let drafts: ComposerDrafts
        let flight: SendFlight

        var body: some View {
            SessionLayout(content: .none, flight: flight) {
                ThreadView(controller: controller, density: .summary, flight: flight)
            } composer: {
                MessageBox(controller: controller, catalog: ClaudeBundledCatalog.catalog,
                           intake: AttachmentIntake(store: FileManager.default.temporaryDirectory), drafts: drafts,
                           draftKey: "a", flight: flight, onRoute: { _ in }, onExtraFolder: { _ in }) {
                    ComposerBar(folderName: "Shuttle", modeName: "Plan", modelName: "Haiku 5.5")
                }
                .padding(EdgeInsets(top: 12, leading: 24, bottom: 18, trailing: 24))
            } panel: {
                EmptyView()
            }
            .environment(\._accessibilityReduceMotion, false)
        }
    }

    private static func textView(in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, text.isEditable { return text }
        return view.subviews.lazy.compactMap(textView(in:)).first
    }

    @Test(arguments: [("Tell me about it", true), ("/model", false)])
    func aMessageFliesFromTheBoxAndACommandDoesNot(text: String, flies: Bool) async throws {
        let engine = ClaudeEngine(executableOverride: URL(fileURLWithPath: "/usr/bin/false"),
                                  projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                  tasksRoot: URL(fileURLWithPath: "/nonexistent"))
        let controller = SessionController(engine: engine,
                                           request: SessionRequest(folder: FileManager.default.temporaryDirectory))
        let (drafts, flight) = (ComposerDrafts(), SendFlight())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Session(controller: controller, drafts: drafts, flight: flight))
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        let box = try #require(Self.textView(in: window.contentView!))
        box.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        try await Task.sleep(for: .milliseconds(100))
        box.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        box.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(drafts.draft(for: "a").text.isEmpty, "the box is empty at once")
        await Self.until { flight.inAir != nil }
        #expect((flight.inAir != nil) == flies)
        guard flies else { return }
        let air = try #require(flight.inAir)
        #expect(air.text == text && air.from.minY > 480 && air.to.maxY < 200, "\(air)")
        #expect(abs(air.to.maxX - 740) < 1, "at the column's trailing edge: \(air.to)")
        box.insertText("next", replacementRange: NSRange(location: 0, length: 0))
        #expect(drafts.draft(for: "a").text == "next", "it takes typing meanwhile")
        await Self.until { flight.hidden == nil }
        #expect(flight.hidden == nil && flight.inAir == nil)
    }
}
