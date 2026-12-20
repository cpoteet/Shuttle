import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

/// Cards above the message box in a key window, driven by mouse and key events sent through the window.
@MainActor
@Suite(.serialized)
struct ApprovalCardWindowTests {
    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
    }

    private final class Log {
        var decisions: [ApprovalDecision] = []
    }

    private struct Harness: View {
        let kind: ApprovalRequest.Kind
        let router: ApprovalKeyRouter
        let drafts: ComposerDrafts
        let controller: SessionController
        let log: Log

        var body: some View {
            VStack(spacing: 0) {
                ApprovalView(request: ApprovalRequest(id: "r", toolCallID: nil, kind: kind), agentName: "Claude",
                             keys: router) { log.decisions.append($0) }
                    .padding(.bottom, 10)
                MessageBox(controller: controller, catalog: ClaudeBundledCatalog.catalog,
                           intake: AttachmentIntake(store: FileManager.default.temporaryDirectory), drafts: drafts,
                           draftKey: "a", approvalKeys: router, onRoute: { _ in }, onExtraFolder: { _ in }) {
                    ComposerBar(folderName: "Shuttle", modeName: "Plan", modelName: "Haiku 5.5")
                }
            }
            .padding(24)
            .frame(width: 720)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    private static func controller() -> SessionController {
        let engine = ClaudeEngine(executableOverride: URL(fileURLWithPath: "/usr/bin/false"),
                                  projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                  tasksRoot: URL(fileURLWithPath: "/nonexistent"))
        return SessionController(engine: engine,
                                 request: SessionRequest(folder: FileManager.default.temporaryDirectory))
    }

    private static func show(_ kind: ApprovalRequest.Kind) async -> (NSWindow, Log, ApprovalKeyRouter) {
        _ = NSApplication.shared
        let log = Log()
        let router = ApprovalKeyRouter(settleTime: .zero)
        let harness = Harness(kind: kind, router: router, drafts: ComposerDrafts(), controller: controller(), log: log)
        let window = KeyWindow(contentRect: NSRect(x: 200, y: 100, width: 720, height: 700), styleMask: [.titled],
                               backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: harness)
        window.makeKeyAndOrderFront(nil)
        await settle()
        return (window, log, router)
    }

    private static func settle() async {
        for _ in 0..<6 {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - Finding views

    private static func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var found: [T] = []
        if let match = view as? T { found.append(match) }
        for subview in view.subviews { found += views(type, in: subview) }
        return found
    }

    private static func field(in window: NSWindow) -> NSTextField? {
        views(NSTextField.self, in: window.contentView!).first { $0.isEditable }
    }

    private static func composer(in window: NSWindow) -> NSTextView? {
        views(NSTextView.self, in: window.contentView!).first { !$0.isFieldEditor }
    }

    private static func isEditing(_ field: NSTextField, in window: NSWindow) -> Bool {
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return false }
        return editor.delegate === field
    }

    // MARK: - Events

    private static func deliver(_ events: [NSEvent], to window: NSWindow) async {
        for event in events { window.sendEvent(event) }
        await settle()
    }

    private static func click(_ view: NSView, in window: NSWindow) async {
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let events = [NSEvent.EventType.leftMouseDown, .leftMouseUp].compactMap { type in
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo
                .systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0)
        }
        await deliver(events, to: window)
    }

    private static func key(_ characters: String, code: UInt16, in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: code)!
    }

    private static func type(_ text: String, in window: NSWindow) async {
        await deliver(text.map { key(String($0), code: 0, in: window) }, to: window)
    }

    private static func pressReturn(in window: NSWindow) async {
        await deliver([key("\r", code: 36, in: window)], to: window)
    }

    /// A key the message box hands to the card, as it does while the box is empty.
    private static func routed(_ key: ApprovalKey, _ router: ApprovalKeyRouter) async {
        #expect(router.handle(key, isRepeat: false))
        await settle()
    }

    // MARK: - Return in a card's text field sends what the field says

    private static let plan = ApprovalRequest.Kind.plan(text: "1. Create hello.txt\n2. Read it back",
                                                        approvals: ApprovalTestData.plan(offersAuto: true))
    private static let bash = ApprovalRequest.Kind.tool(name: "Bash", summary: "touch one.txt", detail: nil,
                                                        sessionRule: "`touch *`", switchMode: nil)
    private static let question = ApprovalRequest.Kind.questions([
        AgentQuestion(question: "Which fruit?", header: "Fruit",
                      options: [.init(label: "Apple", detail: nil), .init(label: "Pear", detail: nil)],
                      allowsMultiple: false),
    ])

    @Test func clickTypeAndReturnInThePlanFeedbackKeepsPlanningWithTheNote() async throws {
        let (window, log, _) = await Self.show(Self.plan)
        defer { window.close() }
        let composer = try #require(Self.composer(in: window))
        #expect(window.firstResponder === composer)
        let field = try #require(Self.field(in: window))
        await Self.click(field, in: window)
        #expect(Self.isEditing(field, in: window))
        await Self.type("use 2 files", in: window)
        #expect(log.decisions.isEmpty)
        await Self.pressReturn(in: window)
        #expect(log.decisions == [.deny(message: "use 2 files", interrupt: false)])
    }

    @Test func returnInTheDenyNoteDeniesWithTheNote() async throws {
        let (window, log, router) = await Self.show(Self.bash)
        defer { window.close() }
        await Self.routed(.tab, router)
        let field = try #require(Self.field(in: window))
        let composer = try #require(Self.composer(in: window))
        window.makeFirstResponder(composer)
        await Self.settle()
        await Self.click(field, in: window)
        #expect(Self.isEditing(field, in: window))
        await Self.type("use 1 file", in: window)
        #expect(log.decisions.isEmpty)
        await Self.pressReturn(in: window)
        #expect(log.decisions == [.deny(message: "use 1 file", interrupt: false)])
    }

    @Test func returnInTheOtherFieldAnswersWithItsText() async throws {
        let (window, log, router) = await Self.show(Self.question)
        defer { window.close() }
        await Self.routed(.digit(3), router)
        let field = try #require(Self.field(in: window))
        let composer = try #require(Self.composer(in: window))
        window.makeFirstResponder(composer)
        await Self.settle()
        await Self.click(field, in: window)
        #expect(Self.isEditing(field, in: window))
        await Self.type("Mango 2", in: window)
        #expect(log.decisions.isEmpty)
        await Self.pressReturn(in: window)
        #expect(log.decisions == [.answer(["Which fruit?": ["Mango 2"]])])
    }

    // MARK: - Opening a card's text field from its key focuses it

    @Test func otherKeyFocusesTheField() async throws {
        let (window, log, router) = await Self.show(Self.question)
        defer { window.close() }
        await Self.routed(.digit(3), router)
        let field = try #require(Self.field(in: window))
        #expect(Self.isEditing(field, in: window))
        await Self.type("Kiwi", in: window)
        await Self.pressReturn(in: window)
        #expect(log.decisions == [.answer(["Which fruit?": ["Kiwi"]])])
    }

    @Test func tabFocusesTheDenyNote() async throws {
        let (window, log, router) = await Self.show(Self.bash)
        defer { window.close() }
        await Self.routed(.tab, router)
        let field = try #require(Self.field(in: window))
        #expect(Self.isEditing(field, in: window))
        await Self.type("not now", in: window)
        await Self.pressReturn(in: window)
        #expect(log.decisions == [.deny(message: "not now", interrupt: false)])
    }

    // MARK: - A card keeps its content's height above the box

    private final class Frames {
        var card: CGRect = .zero
        var box: CGRect = .zero
        var column: CGRect = .zero
    }

    /// The main window's detail column: a long thread, then the card above a 90 pt message box.
    private struct Column: View {
        let kind: ApprovalRequest.Kind
        let router: ApprovalKeyRouter
        let frames: Frames

        var body: some View {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading) {
                        ForEach(0..<80, id: \.self) { Text(verbatim: "Thread row \($0)") }
                    }
                }
                VStack(spacing: 0) {
                    ApprovalView(request: ApprovalRequest(id: "r", toolCallID: nil, kind: kind), agentName: "Claude",
                                 keys: router) { _ in }
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frames.card = $0 }
                        .padding(.bottom, 10)
                    Color.gray
                        .frame(height: 90)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frames.box = $0 }
                }
                .padding(EdgeInsets(top: 12, leading: 24, bottom: 18, trailing: 24))
            }
            .frame(width: 728)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frames.column = $0 }
        }
    }

    /// The card's and the box's frames in a window `height` pt tall; `tab` opens a tool card's Deny note first.
    private static func frames(_ kind: ApprovalRequest.Kind, windowHeight height: CGFloat,
                               tab: Bool = false) async -> Frames {
        let frames = Frames()
        let router = ApprovalKeyRouter(settleTime: .zero)
        let window = NSWindow(contentRect: NSRect(x: 200, y: 100, width: 728, height: height), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Column(kind: kind, router: router, frames: frames))
        window.orderFront(nil)
        await settle()
        if tab {
            _ = router.handle(.tab, isRepeat: false)
            await settle()
        }
        window.close()
        return frames
    }

    private static func lines(_ count: Int) -> String {
        (1...count).map { "Line \($0) of the text" }.joined(separator: "\n")
    }

    private static func plan(_ lines: Int) -> ApprovalRequest.Kind {
        .plan(text: lines == 1 ? "1. One step" : Self.lines(lines),
              approvals: ApprovalTestData.plan(offersAuto: true))
    }

    private static func bash(_ lines: Int) -> ApprovalRequest.Kind {
        .tool(name: "Bash", summary: Self.lines(lines), detail: "Run it", sessionRule: "`touch *`", switchMode: nil)
    }

    private static func expectInside(_ frames: Frames, height: CGFloat) {
        #expect(abs(frames.column.height - height) < 0.5)
        #expect(frames.card.minY >= frames.column.minY)
        #expect(frames.box.maxY <= frames.column.maxY - 18 + 0.5)
        #expect(frames.box.minY >= frames.card.maxY)
    }

    @Test func planTextGrowsToTheCapInATallWindow() async {
        let short = await Self.frames(Self.plan(1), windowHeight: 2000).card.height
        let long = await Self.frames(Self.plan(60), windowHeight: 2000).card.height
        #expect(long - short >= ApprovalLook.plan.cap - 40)
        #expect(long - short <= ApprovalLook.plan.cap)
    }

    @Test func planTextKeepsAReadableHeightInAShortWindow() async {
        let short = await Self.frames(Self.plan(1), windowHeight: 650)
        let long = await Self.frames(Self.plan(60), windowHeight: 650)
        #expect(long.card.height - short.card.height >= ApprovalLook.plan.floor - 40)
        Self.expectInside(long, height: 650)
    }

    @Test func shortPlanIsNotPadded() async {
        let one = await Self.frames(Self.plan(1), windowHeight: 650).card.height
        let three = await Self.frames(Self.plan(3), windowHeight: 650).card.height
        #expect(three - one >= 25)
        #expect(three - one < 60)
    }

    @Test func commandBlockGrowsToEightLinesInATallWindow() async {
        let one = await Self.frames(Self.bash(1), windowHeight: 2000).card.height
        let long = await Self.frames(Self.bash(20), windowHeight: 2000).card.height
        #expect(long - one >= ApprovalLook.command.cap - 35)
        #expect(long - one <= ApprovalLook.command.cap)
    }

    @Test func commandBlockKeepsItsHeightWhenTheNoteOpens() async {
        let one = await Self.frames(Self.bash(1), windowHeight: 650)
        let long = await Self.frames(Self.bash(20), windowHeight: 650)
        let noted = await Self.frames(Self.bash(20), windowHeight: 650, tab: true)
        #expect(long.card.height - one.card.height >= 40)
        #expect(noted.card.height - long.card.height >= 25)
        Self.expectInside(long, height: 650)
        Self.expectInside(noted, height: 650)
    }
    // MARK: - A question card fits the smallest window

    private final class DetailFrames {
        var card: CGRect = .zero
        var box: CGRect = .zero
        var detail: CGRect = .zero
    }

    /// MainWindow's session detail: the thread (at least 120 pt), then the card above the real message box.
    private struct Detail: View {
        let kind: ApprovalRequest.Kind
        let router: ApprovalKeyRouter
        let drafts: ComposerDrafts
        let controller: SessionController
        let frames: DetailFrames

        var body: some View {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading) {
                        ForEach(0..<80, id: \.self) { Text(verbatim: "Thread row \($0)") }
                    }
                }
                .frame(minHeight: 120)
                VStack(spacing: 0) {
                    ApprovalView(request: ApprovalRequest(id: "r", toolCallID: nil, kind: kind), agentName: "Claude",
                                 keys: router) { _ in }
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frames.card = $0 }
                    MessageBox(controller: controller, catalog: ClaudeBundledCatalog.catalog,
                               intake: AttachmentIntake(store: FileManager.default.temporaryDirectory),
                               drafts: drafts, draftKey: "a", approvalKeys: router, onRoute: { _ in },
                               onExtraFolder: { _ in }) {
                        ComposerBar(folderName: "Shuttle", modeName: "Manual", modelName: "Opus 5.5")
                    }
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frames.box = $0 }
                }
                .padding(EdgeInsets(top: 12, leading: 24, bottom: 18, trailing: 24))
                .layoutPriority(1)
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frames.detail = $0 }
        }
    }

    private static let storageQuestion = ApprovalRequest.Kind.questions([
        AgentQuestion(question: "Where should Shuttle keep the session cache between launches?", header: "Storage",
                      options: [
                          .init(label: "SQLite database",
                                detail: "Store sessions in a local SQLite file. Fast lookups and durable across "
                                    + "launches, but adds a schema to migrate."),
                          .init(label: "JSON files",
                                detail: "One JSON file per session in Application Support. Easy to inspect and "
                                    + "diff, slower once there are many sessions."),
                          .init(label: "In memory only",
                                detail: "Rebuild everything from the CLI's history on each launch. Nothing to "
                                    + "migrate, but startup gets slower as history grows."),
                          .init(label: "Core Data",
                                detail: "A lightweight Core Data model. Fits SwiftUI well, but is heavier than the "
                                    + "app needs today."),
                      ],
                      allowsMultiple: false),
    ])

    /// In MainWindow's split view at its 520 pt minimum, with a three-line draft.
    @Test func aFourOptionQuestionFitsTheSmallestWindow() async {
        let frames = DetailFrames()
        let drafts = ComposerDrafts()
        drafts.draft(for: "a").text = "First line of a note\nSecond line\nThird line"
        let window = NSWindow(contentRect: NSRect(x: 200, y: 100, width: 900, height: 520),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let detail = Detail(kind: Self.storageQuestion, router: ApprovalKeyRouter(settleTime: .zero), drafts: drafts,
                            controller: Self.controller(), frames: frames)
        window.contentView = NSHostingView(rootView: NavigationSplitView {
            List { Text("Project") }.navigationSplitViewColumnWidth(min: 200, ideal: 256, max: 400)
        } detail: { detail }.frame(minWidth: 900, minHeight: 520))
        window.orderFront(nil)
        await Self.settle()
        let available = window.contentLayoutRect.height
        window.close()
        #expect(frames.detail.height <= available + 0.5, "detail \(frames.detail), window content \(available)")
        #expect(frames.card.minY >= frames.detail.minY + 120 - 0.5, "card \(frames.card), detail \(frames.detail)")
        #expect(frames.box.maxY <= frames.detail.maxY - 18 + 0.5, "box \(frames.box), detail \(frames.detail)")
        #expect(frames.box.minY >= frames.card.maxY)
    }
}
