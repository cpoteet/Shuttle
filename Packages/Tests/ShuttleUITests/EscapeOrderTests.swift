import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Testing
@testable import ClaudeEngine
@testable import ShuttleUI

@Suite struct EscapeOrderRuleTests {
    @Test(arguments: [false, true], [false, true]) func theListComesFirst(isDetailOpen: Bool, isApprovalOpen: Bool) {
        #expect(EscapeOrder.step(isListOpen: true, isDetailOpen: isDetailOpen, isApprovalOpen: isApprovalOpen,
                                 isRepeat: false) == .closeList)
    }

    @Test func thePanelComesBeforeTheApproval() {
        func step(detail: Bool, approval: Bool) -> EscapeOrder.Step {
            EscapeOrder.step(isListOpen: false, isDetailOpen: detail, isApprovalOpen: approval, isRepeat: false)
        }
        #expect(step(detail: true, approval: true) == .panelBack)
        #expect(step(detail: true, approval: false) == .panelBack)
        #expect(step(detail: false, approval: true) == .approval)
        #expect(step(detail: false, approval: false) == .nothing)
    }

    @Test(arguments: [false, true], [false, true]) func aRepeatDoesNothing(isDetailOpen: Bool, isApprovalOpen: Bool) {
        #expect(EscapeOrder.step(isListOpen: false, isDetailOpen: isDetailOpen, isApprovalOpen: isApprovalOpen,
                                 isRepeat: true) == .nothing)
    }
}

/// Part of that suite so that they take turns: two windows with focus at once disturb each other.
extension ApprovalCardWindowTests {
    /// The card, the message box and an open detail in a key window, driven by real key events.
    @MainActor
    @Suite(.serialized)
    struct EscapeOrderTests {
        enum Focus: CaseIterable, Sendable {
            case box, tool, denyNote, question, otherAnswer, plan, planFeedback, nothing

            static let cards: [Focus] = [.tool, .denyNote, .question, .otherAnswer, .plan, .planFeedback]

            var isField: Bool { self == .denyNote || self == .otherAnswer || self == .planFeedback }

            var request: ApprovalRequest.Kind {
                switch self {
                case .box, .tool, .denyNote, .nothing:
                    .tool(name: "Bash", summary: "touch one.txt", detail: nil, sessionRule: nil, switchMode: nil)
                case .question, .otherAnswer:
                    .questions([AgentQuestion(question: "Which fruit?", header: "Fruit",
                                              options: [.init(label: "Apple", detail: nil)], allowsMultiple: false)])
                case .plan, .planFeedback:
                    .plan(text: "1. Create hello.txt", approvals: ApprovalTestData.plan(offersAuto: false))
                }
            }

            @MainActor var denial: ApprovalDecision {
                switch self {
                case .box, .tool, .denyNote, .nothing: ApprovalChoices.bareDeny
                case .question, .otherAnswer: ApprovalChoices.decline
                case .plan, .planFeedback: ApprovalChoices.planFeedback("")
                }
            }
        }

        @MainActor private final class Desk {
            private final class KeyWindow: NSWindow {
                override var canBecomeKey: Bool { true }
                override var isKeyWindow: Bool { true }
            }

            private final class Log {
                var decisions: [ApprovalDecision] = []
                var focusCard: () -> Void = {}
            }

            private struct Content: View {
                let request: ApprovalRequest.Kind
                let details: PanelDetails
                let drafts: ComposerDrafts
                let controller: SessionController
                let router: ApprovalKeyRouter
                let log: Log
                @FocusState private var isCardFocused: Bool

                var body: some View {
                    SessionLayout(content: details.current == nil ? .none : .detail) {
                        Color.gray
                    } composer: {
                        VStack(spacing: 0) {
                            ApprovalView(request: ApprovalRequest(id: "r", toolCallID: nil, kind: request),
                                         agentName: "Claude", keys: router) { log.decisions.append($0) }
                                .focused($isCardFocused)
                                .onAppear { log.focusCard = { isCardFocused = true } }
                            MessageBox(controller: controller, catalog: ReportedClaudeCatalog.catalog,
                                       intake: AttachmentIntake(store: FileManager.default.temporaryDirectory),
                                       drafts: drafts, draftKey: "a", approvalKeys: router, onRoute: { _ in },
                                       onExtraFolder: { _ in }) {
                                ComposerBar(folderName: "Shuttle", modeName: "Manual", modelName: "Opus 5.5")
                            }
                        }
                    } panel: {
                        if details.current != nil {
                            DetailPanel(details: details, currentTask: { _ in nil }, loadTranscript: { _ in nil },
                                        onClose: {})
                        }
                    }
                    .panelBack(in: details)
                }
            }

            let details = PanelDetails()
            let drafts = ComposerDrafts()
            private let log = Log()
            private let router = ApprovalKeyRouter(settleTime: .zero)
            let window: NSWindow

            var decisions: [ApprovalDecision] { log.decisions }
            var open: Int { details.stack.count }
            var draft: ComposerDraft { drafts.draft(for: "a") }

            private var responder: NSTextView? { window.firstResponder as? NSTextView }
            private var isInBox: Bool { responder?.isFieldEditor == false }
            private var isInField: Bool { responder?.isFieldEditor == true }

            /// Two details lie on each other, so a press that counts twice shows.
            init(_ focus: Focus, card: Focus? = nil) async {
                _ = NSApplication.shared
                let engine = ClaudeEngine(executableOverride: URL(fileURLWithPath: "/usr/bin/false"),
                                          projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                          tasksRoot: URL(fileURLWithPath: "/nonexistent"))
                let controller = SessionController(
                    engine: engine, request: SessionRequest(folder: FileManager.default.temporaryDirectory))
                for path in ["/p/a.swift", "/p/b.swift"] {
                    details.push(.file(FileChange(path: path, isNewFile: false, hunks: []),
                                       folder: URL(fileURLWithPath: "/p")))
                }
                window = KeyWindow(contentRect: NSRect(x: 200, y: 100, width: 1_100, height: 640), styleMask: [.titled],
                                   backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                let host = NSHostingView(rootView: Content(request: (card ?? focus).request, details: details,
                                                           drafts: drafts, controller: controller, router: router,
                                                           log: log))
                host.sizingOptions = []
                window.contentView = host
                window.orderFront(nil)
                await waitUntil { isInBox }
                #expect(isInBox)
                await move(to: focus)
            }

            func close() { window.close() }

            func move(to focus: Focus) async {
                guard focus != .box else { return }
                window.makeFirstResponder(nil)
                guard focus != .nothing else { return }
                log.focusCard()
                await pass()
                await waitUntil { window.firstResponder !== window }
                #expect(!isInBox && !isInField)
                guard focus.isField else { return }
                if focus == .otherAnswer {
                    await press("2", code: 19)
                } else {
                    await press("\t", code: 48)
                }
                await waitUntil { isInField }
                #expect(isInField)
            }

            func press(_ characters: String, code: UInt16, isRepeat: Bool = false) async {
                let event = key(characters, code: code, isRepeat: isRepeat)
                setCurrentEvent(event)
                window.sendEvent(event)
                setCurrentEvent(nil)
                await pass()
            }

            func type(_ text: String) async {
                for character in text { await press(String(character), code: 0) }
            }

            /// A list of one row, in the middle of it.
            func clickTheListsRow() async throws {
                let list = try #require(Self.scrollViews(in: window.contentView!).first {
                    $0.frame.width == SlashListLayout.width
                })
                await window.click(at: list.convert(NSPoint(x: list.bounds.midX, y: list.bounds.midY), to: nil))
            }

            var boxText: String? { Self.box(in: window.contentView!)?.string }

            private static func box(in view: NSView) -> NSTextView? {
                if let text = view as? NSTextView, !text.isFieldEditor { return text }
                return view.subviews.lazy.compactMap(box(in:)).first
            }

            private static func scrollViews(in view: NSView) -> [NSScrollView] {
                view.subviews.flatMap { ($0 as? NSScrollView).map { [$0] } ?? scrollViews(in: $0) }
            }

            /// One key press that reaches the card twice, as one in its text field can.
            func escapeArrivingTwice() async {
                setCurrentEvent(key("\u{1B}", code: 53, isRepeat: false))
                for _ in 0..<2 { #expect(router.handle(.cancel, isRepeat: false)) }
                setCurrentEvent(nil)
                await pass()
            }

            private func key(_ characters: String, code: UInt16, isRepeat: Bool) -> NSEvent {
                NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                 context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                 isARepeat: isRepeat, keyCode: code)!
            }

            /// Held keys and keys that arrive twice are told by it, and only the app's own event loop sets it.
            private func setCurrentEvent(_ event: NSEvent?) {
                NSApp.setValue(event, forKey: "currentEvent")
                #expect(NSApp.currentEvent === event)
            }

            func escape(isRepeat: Bool = false) async { await press("\u{1B}", code: 53, isRepeat: isRepeat) }

            func holdEscape() async {
                await escape()
                for _ in 0..<10 { await escape(isRepeat: true) }
            }

            private func pass() async {
                window.contentView?.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }

            func waitUntil(_ condition: () -> Bool) async {
                for _ in 0..<200 where !condition() { await pass() }
            }
        }

        @Test func escapeInTheMessageBoxGoesBackBeforeItDenies() async {
            let desk = await Desk(.box)
            await desk.escape()
            #expect(desk.open == 1)
            await desk.escape()
            #expect(desk.open == 0)
            #expect(desk.decisions.isEmpty)
            await desk.escape()
            #expect(desk.decisions == [Focus.box.denial])
            desk.close()
        }

        @Test(arguments: Focus.cards) func escapeOnAFocusedCardGoesBackFirst(focus: Focus) async {
            let desk = await Desk(focus)
            await desk.escape()
            #expect(desk.open == 1)
            await desk.escape()
            #expect(desk.open == 0)
            #expect(desk.decisions.isEmpty)
            await desk.escape()
            #expect(desk.decisions == [focus.denial])
            desk.close()
        }

        @Test func escapeWithNothingFocusedGoesBack() async {
            let desk = await Desk(.nothing)
            await desk.escape()
            #expect(desk.open == 1)
            await desk.escape()
            #expect(desk.open == 0)
            await desk.escape()
            #expect(desk.decisions.isEmpty)
            desk.close()
        }

        @Test(arguments: Focus.allCases) func aHeldEscapeNeverDenies(focus: Focus) async {
            let desk = await Desk(focus)
            await desk.holdEscape()
            #expect(desk.open == 1)
            await desk.holdEscape()
            #expect(desk.open == 0)
            #expect(desk.decisions.isEmpty)
            desk.close()
        }

        @Test(arguments: [Focus.tool, .question, .plan]) func aKeyThatArrivesTwiceGoesBackOnce(focus: Focus) async {
            let desk = await Desk(focus)
            await desk.escapeArrivingTwice()
            #expect(desk.open == 1)
            await desk.escapeArrivingTwice()
            #expect(desk.open == 0)
            #expect(desk.decisions.isEmpty)
            desk.close()
        }

        @Test func escapeWithTextInTheBoxStillGoesBack() async {
            let desk = await Desk(.box)
            await desk.press("/", code: 44)
            #expect(desk.draft.openToken != nil)
            await desk.holdEscape()
            #expect(desk.draft.openToken == nil)
            #expect(desk.open == 2)
            await desk.escape()
            #expect(desk.open == 1)
            await desk.escape()
            #expect(desk.open == 0)
            await desk.escape()
            #expect(desk.draft.text == "/")
            #expect(desk.decisions.isEmpty)
            desk.close()
        }

        @Test(arguments: [Focus.tool, .denyNote, .question, .plan, .nothing], [true, false])
        func theListCloses(whenTheFocusGoesTo focus: Focus, hasDetail: Bool) async {
            let desk = await Desk(.box, card: focus)
            if !hasDetail { desk.details.closeAll() }
            await desk.type("fix /")
            #expect(desk.draft.openToken != nil)
            await desk.move(to: focus)
            #expect(desk.draft.openToken == nil)
            await desk.escape()
            #expect(desk.open == (hasDetail ? 1 : 0))
            #expect(desk.decisions == (hasDetail || focus == .nothing ? [] : [focus.denial]))
            desk.close()
        }

        @Test func aClickOnTheListsRowStillPicks() async throws {
            let desk = await Desk(.box)
            await desk.type("/compac")
            try await desk.clickTheListsRow()
            await desk.waitUntil { desk.draft.text != "/compac" }
            #expect(desk.draft.text == "/compact ")
            #expect(desk.open == 2)
            desk.close()
        }

        @Test func aTextChangedOutsideTheBoxOpensNoList() async {
            let desk = await Desk(.box)
            await desk.type("fix /")
            await desk.move(to: .tool)
            desk.window.undoManager?.undo()
            #expect(desk.draft.text != "fix /")
            desk.window.undoManager?.redo()
            #expect(desk.draft.text == "fix /")
            #expect(desk.draft.openToken == nil)
            for _ in 0..<2 {
                desk.draft.insert(Self.compact)
                #expect(desk.draft.text == "/compact fix /")
                #expect(desk.draft.openToken == nil)
                await desk.waitUntil { desk.boxText == desk.draft.text }
            }
            desk.close()
        }

        @Test func typingAfterAPickInThePlusMenuOpensTheList() async {
            let desk = await Desk(.box)
            await desk.type("fix /")
            for _ in 0..<2 { desk.draft.insert(Self.compact) }
            await desk.waitUntil { desk.boxText == desk.draft.text }
            #expect(desk.draft.openToken == nil)
            await desk.type("r")
            #expect(desk.draft.text == "/compact fix /r")
            #expect(desk.draft.openToken?.query == "r")
            desk.close()
        }

        private static let compact = SlashCommand(name: "compact", summary: "", argumentHint: nil, aliases: [],
                                                  isAvailable: true, group: .command)
    }
}
