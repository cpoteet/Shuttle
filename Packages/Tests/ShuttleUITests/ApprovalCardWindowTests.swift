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
        var opened: [URL] = []
    }

    private struct Harness: View {
        let kind: ApprovalRequest.Kind
        var link: URL?
        let router: ApprovalKeyRouter
        let drafts: ComposerDrafts
        let controller: SessionController
        let log: Log

        var body: some View {
            VStack(spacing: 0) {
                ApprovalView(request: ApprovalRequest(id: "r", toolCallID: nil, kind: kind, link: link), agentName: "Claude",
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
            .environment(\.openURL, OpenURLAction { url in
                log.opened.append(url)
                return .handled
            })
        }
    }

    static func controller() -> SessionController {
        let engine = ClaudeEngine(executableOverride: URL(fileURLWithPath: "/usr/bin/false"),
                                  projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                  tasksRoot: URL(fileURLWithPath: "/nonexistent"))
        return SessionController(engine: engine,
                                 request: SessionRequest(folder: FileManager.default.temporaryDirectory))
    }

    private static func show(_ kind: ApprovalRequest.Kind, link: URL? = nil) async -> (NSWindow, Log, ApprovalKeyRouter) {
        _ = NSApplication.shared
        let log = Log()
        let router = ApprovalKeyRouter(settleTime: .zero)
        let harness = Harness(kind: kind, link: link, router: router, drafts: ComposerDrafts(), controller: controller(), log: log)
        let window = KeyWindow(contentRect: NSRect(x: 200, y: 100, width: 720, height: 700), styleMask: [.titled],
                               backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: harness)
        window.makeKeyAndOrderFront(nil)
        await settle()
        return (window, log, router)
    }

    static func settle() async {
        for _ in 0..<6 {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    // MARK: - Finding views

    static func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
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

    // MARK: - Cards that come and go

    @MainActor @Observable final class Requests {
        var waiting: [ApprovalRequest] = []
        @ObservationIgnored var decisions: [String: ApprovalDecision] = [:]
        @ObservationIgnored var heights: [CGFloat] = []
    }

    private struct Marker: NSViewRepresentable {
        final class View: NSView {}
        func makeNSView(context: Context) -> View { View() }
        func updateNSView(_ view: View, context: Context) {}
    }

    private struct StageHarness: View {
        let requests: Requests
        let router: ApprovalKeyRouter

        var body: some View {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                ApprovalStage(request: requests.waiting.first) { request in
                    ApprovalView(request: request, agentName: "Agent", keys: router) { decision in
                        requests.decisions[request.id] = decision
                        requests.waiting.removeFirst()
                    }
                    .background(Marker())
                    .padding(.bottom, 10)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { requests.heights.append($0) }
                Color.gray.frame(height: 90)
            }
            .frame(width: 720, height: 700)
        }
    }

    private static func stage(settleTime: Duration = .zero) async -> (NSWindow, Requests, ApprovalKeyRouter) {
        let requests = Requests()
        let router = ApprovalKeyRouter(settleTime: settleTime, confirmTime: settleTime)
        let window = KeyWindow(contentRect: NSRect(x: 200, y: 100, width: 720, height: 700), styleMask: [.borderless],
                               backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: StageHarness(requests: requests, router: router))
        window.makeKeyAndOrderFront(nil)
        await settle()
        return (window, requests, router)
    }

    private static func request(_ id: String, _ kind: ApprovalRequest.Kind = bash) -> ApprovalRequest {
        ApprovalRequest(id: id, toolCallID: nil, kind: kind)
    }

    private static func cards(in window: NSWindow) -> Int { views(Marker.View.self, in: window.contentView!).count }

    private static func place(of text: String, in window: NSWindow) async throws -> NSPoint {
        let found = try await AccessibilityText.frames(in: window.contentView!) { $0.contains(text) }
        let frame = try #require(found.first { $0.text == text }?.frame, "\(found.map(\.text))")
        return window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
    }

    @Test func aCardTakesClicksAtOnce() async throws {
        let (window, requests, _) = await Self.stage()
        defer { window.close() }
        requests.waiting = [Self.request("first")]
        try await Task.sleep(for: .milliseconds(500))
        let allow = try await Self.place(of: "1, Allow", in: window)
        requests.waiting = []
        try await Task.sleep(for: .milliseconds(600))

        requests.waiting = [Self.request("second")]
        try await Task.sleep(for: .milliseconds(20))
        await window.click(at: allow)
        #expect(requests.decisions["second"] == .allow)
    }

    @Test func theNextCardDoesNotFallFirst() async throws {
        let (window, requests, router) = await Self.stage(settleTime: .milliseconds(300))
        defer { window.close() }
        requests.waiting = [Self.request("first"), Self.request("second")]
        try await Task.sleep(for: .milliseconds(500))
        let height = try #require(requests.heights.last)
        #expect(height > 100)
        requests.heights = []
        #expect(router.handle(.confirm, isRepeat: false))
        try await Task.sleep(for: .milliseconds(60))
        #expect(requests.decisions == ["first": .allow])
        #expect(!router.handle(.confirm, isRepeat: false), "a late Return isn't for the next card")
        #expect(Self.cards(in: window) == 1)
        try await Task.sleep(for: .milliseconds(500))
        #expect(requests.heights.allSatisfy { abs($0 - height) < 1 }, "\(requests.heights)")
        #expect(router.handle(.digit(1), isRepeat: false))
        #expect(requests.decisions["second"] == .allow)
    }

    @Test func anAnsweredCardSinksOutOfReach() async throws {
        let (window, requests, router) = await Self.stage()
        defer { window.close() }
        requests.waiting = [Self.request("only")]
        try await Task.sleep(for: .milliseconds(500))
        let allow = try await Self.place(of: "1, Allow", in: window)
        #expect(router.handle(.digit(1), isRepeat: false))
        try await Task.sleep(for: .milliseconds(60))
        #expect(requests.heights.last == 0, "the thread has the room at once")
        #expect(Self.cards(in: window) == 1, "it still sinks")
        #expect(!router.hasCard && !router.handle(.confirm, isRepeat: false))
        requests.decisions = [:]
        await window.click(at: allow)
        #expect(requests.decisions.isEmpty)
        try await Task.sleep(for: .milliseconds(600))
        #expect(Self.cards(in: window) == 0)
    }

    @Test func aCardThatComesWhileOneSinksIsTheOnlyOne() async throws {
        let (window, requests, router) = await Self.stage()
        defer { window.close() }
        requests.waiting = [Self.request("first")]
        try await Task.sleep(for: .milliseconds(500))
        #expect(router.handle(.digit(1), isRepeat: false))
        try await Task.sleep(for: .milliseconds(80))
        requests.waiting = [Self.request("second")]
        try await Task.sleep(for: .milliseconds(700))
        #expect(Self.cards(in: window) == 1)
        #expect((requests.heights.last ?? 0) > 100)
        #expect(router.handle(.digit(1), isRepeat: false))
        #expect(requests.decisions["second"] == .allow)
    }

    /// An agent that turns an answer down asks again with the same id, while the card may still sink.
    @Test func aRequestThatComesBackTakesAnAnswerAgain() async throws {
        let (window, requests, router) = await Self.stage(settleTime: .seconds(1))
        defer { window.close() }
        requests.waiting = [Self.request("same", Self.plan)]
        try await Task.sleep(for: .milliseconds(1_300))
        #expect(router.handle(.digit(1), isRepeat: false))
        #expect(requests.decisions["same"] != nil)
        requests.decisions = [:]
        try await Task.sleep(for: .milliseconds(80))
        requests.waiting = [Self.request("same", Self.plan)]
        try await Task.sleep(for: .milliseconds(80))
        #expect(!router.handle(.confirm, isRepeat: false), "a late Return isn't for it")
        try await Task.sleep(for: .milliseconds(1_300))
        #expect(Self.cards(in: window) == 1 && router.hasCard)
        #expect(router.handle(.digit(1), isRepeat: false))
        #expect(requests.decisions["same"] != nil)
    }

    @Test func twoQuestionsSayWhichOne() async throws {
        func question(_ text: String) -> AgentQuestion {
            AgentQuestion(question: text, header: nil, options: [.init(label: "Yes " + text, detail: nil)],
                          allowsMultiple: false)
        }
        let (window, requests, router) = await Self.stage()
        defer { window.close() }
        let view = try #require(window.contentView)
        requests.waiting = [Self.request("two", .questions([question("A?"), question("B?")]))]
        #expect(try await AccessibilityText.read(in: view) { $0.contains("1 of 2") }.contains("1 of 2"))
        #expect(router.handle(.digit(1), isRepeat: false))
        let second = try await AccessibilityText.read(in: view) { $0.contains("2 of 2") }
        #expect(second.contains("2 of 2") && second.contains("B?"), "\(second)")
        #expect(router.handle(.digit(1), isRepeat: false))
        #expect(router.handle(.confirm, isRepeat: false))
        #expect(requests.decisions["two"] == .answer(["A?": ["Yes A?"], "B?": ["Yes B?"]]))

        requests.waiting = [Self.request("one", .questions([question("C?")]))]
        let single = try await AccessibilityText.read(in: view) { $0.contains("C?") }
        #expect(single.contains("C?") && !single.contains { $0.contains(" of ") }, "\(single)")
    }

    @Test func aPlanStartsOpenAndFolds() async throws {
        let (window, requests, router) = await Self.stage()
        defer { window.close() }
        let view = try #require(window.contentView)
        requests.waiting = [Self.request("plan", Self.plan)]
        func hasText(_ texts: [String]) -> Bool { texts.contains { $0.contains("Create hello.txt") } }
        let open = try await AccessibilityText.read(in: view, until: hasText)
        #expect(hasText(open), "\(open)")
        let choices = ApprovalChoices.forPlan(approvals: ApprovalTestData.plan(offersAuto: true)).map(\.title)
            .filter { title in open.contains { $0.contains(title) } }
        #expect(choices.count >= 2, "\(open)")

        #expect(try await AccessibilityText.press("Fold plan", in: view))
        let folded = try await AccessibilityText.read(in: view) { !hasText($0) && !$0.isEmpty }
        #expect(!hasText(folded) && folded.contains("Plan"), "\(folded)")
        #expect(choices.allSatisfy { title in folded.contains { $0.contains(title) } }, "\(folded)")
        #expect(router.handle(.digit(1), isRepeat: false))
        #expect(requests.decisions["plan"] != nil)
    }

    // MARK: - Return in a card's text field sends what the field says

    private static let plan = ApprovalRequest.Kind.plan(text: "1. Create hello.txt\n2. Read it back",
                                                        approvals: ApprovalTestData.plan(offersAuto: true))
    static let bash = ApprovalRequest.Kind.tool(name: "Bash", summary: "touch one.txt", detail: nil,
                                                        sessionRule: "`touch *`", switchMode: nil)
    private static let question = ApprovalRequest.Kind.questions([
        AgentQuestion(question: "Which fruit?", header: "Fruit",
                      options: [.init(label: "Apple", detail: nil), .init(label: "Pear", detail: nil)],
                      allowsMultiple: false),
    ])

    @Test func theLinkButtonOpensTheAddressAndDoesNotAnswer() async throws {
        let link = try #require(URL(string: "https://example.com/in?state=a"))
        let (window, log, _) = await Self.show(.tool(name: "Sign in", summary: link.absoluteString, detail: nil,
                                                     sessionRule: nil, switchMode: nil), link: link)
        defer { window.close() }
        let content = try #require(window.contentView)
        #expect(try await AccessibilityText.press("Open in Browser", in: content))
        await Self.settle()
        #expect(log.opened == [link])
        #expect(log.decisions.isEmpty)
    }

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

    @Test func aCommandOutOfSightSaysSo() async {
        #expect(ApprovalLook.scrollHint(for: Self.lines(20)) == "20 lines. Scroll to read them all.")
        #expect(ApprovalLook.scrollHint(for: "one") == "Scroll to read all of it.")
        let line = await Self.frames(Self.bash(5), windowHeight: 2000).card.height
            - Self.frames(Self.bash(4), windowHeight: 2000).card.height
        let eight = await Self.frames(Self.bash(8), windowHeight: 2000).card.height
        let seven = await Self.frames(Self.bash(7), windowHeight: 2000).card.height
        let nine = await Self.frames(Self.bash(9), windowHeight: 2000).card.height
        #expect(abs(eight - seven - line) < 2)
        #expect(nine - eight >= 15)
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

extension ApprovalCardWindowTests {
    /// The card of a session without a folder, above the message box in a key window, with a panel the test answers.
    @MainActor
    @Suite(.serialized)
    struct FolderChoiceTests {
        private final class KeyWindow: NSWindow {
            override var canBecomeKey: Bool { true }
            override var isKeyWindow: Bool { true }
        }

        @MainActor @Observable fileprivate final class Desk {
            var request: ApprovalRequest?
            @ObservationIgnored var decisions: [ApprovalDecision] = []
            @ObservationIgnored var panelsOpened = 0
            @ObservationIgnored var keysDown: Set<UInt16> = []
            var keyLimit = Duration.seconds(30)
            @ObservationIgnored var focusCard: () -> Void = {}
            /// Shows a real sheet on the window while the panel is open.
            @ObservationIgnored var usesSheet = false
            @ObservationIgnored let router = ApprovalKeyRouter(settleTime: .zero)
            @ObservationIgnored let window: NSWindow
            @ObservationIgnored private var panel: CheckedContinuation<URL?, Never>?
            @ObservationIgnored private var sheet: NSWindow?

            var isPanelOpen: Bool { panel != nil }
            @ObservationIgnored var wasPanelCancelled = false

            init(_ place: SavePlace?, requester: String? = nil, name: String = "Write",
                 summary: String = "/Users/me/Trips/list.md", detail: String? = nil) async {
                _ = NSApplication.shared
                window = KeyWindow(contentRect: NSRect(x: 200, y: 100, width: 720, height: 600), styleMask: [.titled],
                                   backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                request = ApprovalRequest(id: "r", toolCallID: nil,
                                          kind: .tool(name: name, summary: summary, detail: detail, sessionRule: nil,
                                                      switchMode: nil), requester: requester, place: place)
                window.contentView = NSHostingView(rootView: DeskView(desk: self, controller: controller()))
                window.makeKeyAndOrderFront(nil)
                await waitUntil { self.router.hasCard && self.window.firstResponder is NSTextView }
            }

            func chooseFolder() async -> URL? {
                panelsOpened += 1
                if usesSheet {
                    let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                                         backing: .buffered, defer: false)
                    sheet.isReleasedWhenClosed = false
                    self.sheet = sheet
                    window.beginSheet(sheet) { _ in }
                }
                defer { wasPanelCancelled = Task.isCancelled }
                return await withCheckedContinuation { panel = $0 }
            }

            func closePanel(choosing folder: String?) async {
                if let sheet { window.endSheet(sheet) }
                sheet = nil
                panel?.resume(returning: folder.map { URL(fileURLWithPath: $0) })
                panel = nil
                await settle()
            }

            func press(_ characters: String, code: UInt16, isRepeat: Bool = false) async {
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: isRepeat, keyCode: code)
                NSApp.setValue(event, forKey: "currentEvent")
                window.sendEvent(event!)
                NSApp.setValue(nil, forKey: "currentEvent")
                await settle()
            }

            func pressReturn(isRepeat: Bool = false) async { await press("\r", code: 36, isRepeat: isRepeat) }
            func escape(isRepeat: Bool = false) async { await press("\u{1B}", code: 53, isRepeat: isRepeat) }

            func waitUntil(_ condition: () -> Bool) async {
                for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
            }

            func texts() async throws -> [String] {
                try await AccessibilityText.read(in: window.contentView!) { $0.contains { $0.contains("Deny") } }
            }
        }

        private struct DeskView: View {
            let desk: Desk
            let controller: SessionController
            @State private var drafts = ComposerDrafts()
            @FocusState private var isCardFocused: Bool

            var body: some View {
                VStack(spacing: 0) {
                    ApprovalStage(request: desk.request) { request in
                        ApprovalView(request: request, agentName: "Claude", keys: desk.router,
                                     chooseFolder: desk.chooseFolder) { desk.decisions.append($0) }
                            .focused($isCardFocused)
                            .onAppear { desk.focusCard = { isCardFocused = true } }
                    }
                    MessageBox(controller: controller, catalog: ClaudeBundledCatalog.catalog,
                               intake: AttachmentIntake(store: FileManager.default.temporaryDirectory), drafts: drafts,
                               draftKey: "a", approvalKeys: desk.router, onRoute: { _ in }, onExtraFolder: { _ in }) {
                        ComposerBar(folderName: "No folder", modeName: "Manual", modelName: "Haiku 5.5")
                    }
                }
                .environment(\.heldKey, HeldKey(pressed: HeldKey().pressed, isDown: { desk.keysDown.contains($0) },
                                               limit: desk.keyLimit))
                .padding(24)
                .frame(width: 720)
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }

        private static let saveInTrips = NoFolderApprovals.save(in: URL(fileURLWithPath: "/tmp/trips"))

        // MARK: - What each card shows

        /// The rows in the order VoiceOver reads them.
        private static func rows(_ desk: Desk) async throws -> [String] {
            let titles = ["Allow", "Choose a folder…", "Choose another folder…", "Deny", "No folder chosen yet"]
            let texts = try await desk.texts()
            return texts.compactMap { text in
                titles.first { text == $0 || text.hasSuffix(", " + $0) }
            }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
        }

        @Test(arguments: [
            (SavePlace?.some(.file), String?.none, ["Allow", "Choose another folder…", "Deny"]),
            (.some(.command), nil, ["Allow", "Choose another folder…", "Deny"]),
            (.some(.existingFile), nil, ["Allow", "Deny"]),
            (.some(.ownFolder), nil, ["No folder chosen yet", "Choose a folder…", "Allow", "Deny"]),
            (nil, nil, ["Allow", "Deny"]),
            (.some(.file), "Atlas", ["Allow", "Deny"]),
            (.some(.ownFolder), "Atlas", ["No folder chosen yet", "Allow", "Deny"]),
        ])
        func eachRequestShowsItsRows(place: SavePlace?, requester: String?, rows: [String]) async throws {
            let desk = await Desk(place, requester: requester)
            defer { desk.window.close() }
            #expect(try await Self.rows(desk) == rows)
        }

        /// Wrapped or scrolled, never cut: the whole text is there, and a longer path makes a taller card.
        @Test func aLongPathIsReadableInFull() async throws {
            let folders = (1...12).map { "A folder with a long name \($0)" }.joined(separator: "/")
            let long = "/Users/me/\(folders)/list.md"
            let short = await Desk(.file)
            let shortHeight = Self.cardHeight(short)
            short.window.close()
            let desk = await Desk(.file, summary: long)
            defer { desk.window.close() }
            #expect(try await desk.texts().contains(long))
            #expect(Self.cardHeight(desk) > shortHeight + 30)
        }

        private static func cardHeight(_ desk: Desk) -> CGFloat {
            views(NSScrollView.self, in: desk.window.contentView!).map(\.frame.height).max() ?? 0
        }

        // MARK: - The panel

        @Test(arguments: [false, true]) func returnOnChooseAFolderOpensThePanel(isCardFocused: Bool) async {
            let desk = await Desk(.ownFolder)
            defer { desk.window.close() }
            if isCardFocused {
                desk.focusCard()
                await desk.waitUntil { !(desk.window.firstResponder is NSTextView) }
            }
            await desk.pressReturn()
            await desk.waitUntil { desk.isPanelOpen }
            #expect(desk.panelsOpened == 1)
            #expect(desk.decisions.isEmpty)
            await desk.closePanel(choosing: "/tmp/trips")
            #expect(desk.decisions == [Self.saveInTrips])
        }

        @Test func theDigitOpensThePanelToo() async {
            let desk = await Desk(.command)
            defer { desk.window.close() }
            await desk.press("2", code: 19)
            await desk.waitUntil { desk.isPanelOpen }
            await desk.closePanel(choosing: "/tmp/trips")
            #expect(desk.decisions == [Self.saveInTrips])
        }

        @Test func escapeStillDenies() async {
            let desk = await Desk(.ownFolder)
            defer { desk.window.close() }
            await desk.escape(isRepeat: true)
            #expect(desk.decisions.isEmpty)
            await desk.escape()
            #expect(desk.decisions == [ApprovalChoices.bareDeny])
            #expect(desk.panelsOpened == 0)
        }

        /// The panel's own default button would take the repeats of the Return that opened it.
        @Test func thePanelWaitsForTheKeyToBeReleased() async {
            let desk = await Desk(.ownFolder)
            defer { desk.window.close() }
            desk.keysDown = [36]
            await desk.pressReturn()
            for _ in 0..<5 { await desk.pressReturn(isRepeat: true) }
            #expect(desk.panelsOpened == 0)
            #expect(desk.decisions.isEmpty)
            #expect(desk.router.handle(.digit(2), isRepeat: false))
            #expect(desk.decisions.isEmpty)
            desk.keysDown = []
            await desk.waitUntil { desk.isPanelOpen }
            #expect(desk.panelsOpened == 1)
            await desk.closePanel(choosing: nil)
        }

        @Test func aKeyThatNeverComesUpGivesTheCardBack() async {
            let desk = await Desk(.ownFolder)
            defer { desk.window.close() }
            desk.keysDown = [36]
            desk.keyLimit = .milliseconds(300)
            await desk.pressReturn()
            #expect(desk.decisions.isEmpty)
            await desk.waitUntil {
                _ = desk.router.handle(.digit(2), isRepeat: false)
                return !desk.decisions.isEmpty
            }
            #expect(desk.panelsOpened == 0)
            #expect(desk.decisions == [.allow])
        }

        /// A plain sheet: a real `NSOpenPanel` stops the test runner's own run loop when it closes.
        @Test func thePanelClosesWithItsTask() async {
            let window = KeyWindow(contentRect: NSRect(x: 200, y: 100, width: 720, height: 600), styleMask: [.titled],
                                   backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.orderFront(nil)
            let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                                 backing: .buffered, defer: false)
            sheet.isReleasedWhenClosed = false
            let choosing = Task {
                await SystemFolderActions.untilCancelled {
                    await window.beginSheet(sheet)
                } close: {
                    window.endSheet(sheet, returnCode: .cancel)
                }
            }
            for _ in 0..<500 where window.attachedSheet == nil { try? await Task.sleep(for: .milliseconds(10)) }
            #expect(window.attachedSheet === sheet)
            choosing.cancel()
            for _ in 0..<500 where window.attachedSheet != nil { try? await Task.sleep(for: .milliseconds(10)) }
            #expect(window.attachedSheet == nil)
            if window.attachedSheet != nil { window.endSheet(sheet) }
            #expect(await choosing.value == .cancel)
        }

        @Test(arguments: [false, true]) func aCancelledPanelLeavesTheCardAsItWas(isCardFocused: Bool) async {
            let desk = await Desk(.ownFolder)
            defer { desk.window.close() }
            desk.usesSheet = true
            if isCardFocused {
                desk.focusCard()
                await desk.waitUntil { !(desk.window.firstResponder is NSTextView) }
            }
            for opened in 1...2 {
                await desk.pressReturn()
                await desk.waitUntil { desk.isPanelOpen }
                #expect(desk.panelsOpened == opened)
                await desk.closePanel(choosing: nil)
                await desk.escape(isRepeat: true)
                #expect(desk.decisions.isEmpty)
            }
            await desk.press("2", code: 19)
            #expect(desk.decisions == [.allow])
        }

        @Test(arguments: [false, true]) func theCardTakesNoAnswerWhileThePanelIsOpen(isCardFocused: Bool) async {
            let desk = await Desk(.ownFolder)
            defer { desk.window.close() }
            if isCardFocused {
                desk.focusCard()
                await desk.waitUntil { !(desk.window.firstResponder is NSTextView) }
            }
            await desk.press("1", code: 18)
            await desk.waitUntil { desk.isPanelOpen }
            for isRepeat in [false, true] {
                await desk.pressReturn(isRepeat: isRepeat)
                await desk.press("2", code: 19, isRepeat: isRepeat)
                await desk.press("3", code: 20, isRepeat: isRepeat)
                await desk.escape(isRepeat: isRepeat)
                for key in [ApprovalKey.confirm, .cancel, .digit(1), .digit(2), .digit(3), .tab] {
                    #expect(desk.router.handle(key, isRepeat: isRepeat))
                }
            }
            #expect(desk.decisions.isEmpty)
            #expect(desk.panelsOpened == 1)
            await desk.closePanel(choosing: "/tmp/trips")
            #expect(desk.decisions == [Self.saveInTrips])
        }

        /// The card is still there to sink, but its panel isn't its any more.
        @Test func aWithdrawnRequestTakesItsFolderPanelAlongAtOnce() async {
            let desk = await Desk(.file)
            defer { desk.window.close() }
            await desk.press("2", code: 19)
            await desk.waitUntil { desk.isPanelOpen }
            #expect(desk.isPanelOpen)
            desk.request = nil
            try? await Task.sleep(for: .milliseconds(100))
            await desk.closePanel(choosing: "/tmp/trips")
            #expect(desk.wasPanelCancelled && desk.decisions.isEmpty)
        }

        @Test func aKeyReleasedAfterTheRequestIsGoneOpensNoPanel() async {
            let desk = await Desk(.file)
            defer { desk.window.close() }
            desk.keysDown = [19]
            await desk.press("2", code: 19)
            desk.request = nil
            try? await Task.sleep(for: .milliseconds(60))
            desk.keysDown = []
            try? await Task.sleep(for: .milliseconds(200))
            #expect(desk.panelsOpened == 0)
        }

        @Test func choosingAfterTheRequestIsGoneDoesNothing() async {
            let desk = await Desk(.file)
            defer { desk.window.close() }
            await desk.press("2", code: 19)
            await desk.waitUntil { desk.isPanelOpen }
            desk.request = nil
            await desk.waitUntil { !desk.router.hasCard }
            await desk.closePanel(choosing: "/tmp/trips")
            #expect(desk.decisions.isEmpty)
            #expect(desk.wasPanelCancelled)
        }

        @Test func anotherSessionsCardGetsNoAnswerFromThePanel() async {
            let desk = await Desk(.file)
            defer { desk.window.close() }
            await desk.press("2", code: 19)
            await desk.waitUntil { desk.isPanelOpen }
            desk.request = ApprovalRequest(id: "other", toolCallID: nil, kind: ApprovalCardWindowTests.bash)
            await settle()
            await desk.closePanel(choosing: "/tmp/trips")
            #expect(desk.decisions.isEmpty)
            #expect(desk.router.handle(.confirm, isRepeat: false))
            #expect(desk.decisions == [.allow])
        }
    }

    @Test func aHeldKeyIsWaitedFor() async {
        var checks = 0
        #expect(await HeldKey(isDown: { _ in checks += 1; return checks < 4 }).release(of: 36))
        #expect(checks == 4)
        #expect(await HeldKey(isDown: { _ in Issue.record("no key was pressed"); return false }).release(of: nil))
        #expect(await !HeldKey(isDown: { _ in true }, limit: .milliseconds(50)).release(of: 36))
        let stuck = Task { await HeldKey(isDown: { _ in true }).release(of: 36) }
        stuck.cancel()
        #expect(await !stuck.value)
    }

    // MARK: - Sub-sessions

    private static let subSession = ApprovalRequest.Kind.subSession(title: "Notes", brief: "Read them.", model: nil)

    @Test func aSubSessionStartsWithReturn() async {
        let (window, log, router) = await Self.show(Self.subSession)
        defer { window.close() }
        await Self.routed(.confirm, router)
        await Self.routed(.cancel, router)
        #expect(log.decisions == [.allow])
    }

    @Test func notNowTakesATypedNote() async throws {
        let (window, log, router) = await Self.show(Self.subSession)
        defer { window.close() }
        await Self.routed(.tab, router)
        let field = try #require(Self.field(in: window))
        #expect(Self.isEditing(field, in: window))
        await Self.type("1 later", in: window)
        #expect(log.decisions.isEmpty)
        await Self.pressReturn(in: window)
        #expect(log.decisions == [.deny(message: "1 later", interrupt: false)])
    }
}
