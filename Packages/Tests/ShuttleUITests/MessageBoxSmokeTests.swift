import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import ClaudeEngine
@testable import ShuttleUI

/// Lays out the message box in a window; a send runs /usr/bin/false, never a CLI.
@MainActor
struct MessageBoxSmokeTests {
    private static func controller() -> SessionController {
        let engine = ClaudeEngine(executableOverride: URL(fileURLWithPath: "/usr/bin/false"),
                                  projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                  tasksRoot: URL(fileURLWithPath: "/nonexistent"))
        return SessionController(engine: engine,
                                 request: SessionRequest(folder: FileManager.default.temporaryDirectory))
    }

    private static func box(_ drafts: ComposerDrafts, key: String = "a", keys: ApprovalKeyRouter? = nil,
                            controller: SessionController = controller(),
                            catalog: EngineCatalog = ReportedClaudeCatalog.catalog,
                            routes: @escaping (CommandRoute) -> Void = { _ in }) -> some View {
        MessageBox(controller: controller, catalog: catalog,
                   intake: AttachmentIntake(store: FileManager.default.temporaryDirectory),
                   drafts: drafts, draftKey: key, approvalKeys: keys, onRoute: routes, onExtraFolder: { _ in }) {
            ComposerBar(folderName: "Shuttle", modeName: "Manual", modelName: "Opus 5.5 · High")
        }
        .frame(width: 680)
    }

    private static func settle(_ view: NSView) async {
        for _ in 0..<5 {
            view.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func boxGrowsWithItsTextUpToEightLines() async {
        let drafts = ComposerDrafts()
        let host = NSHostingView(rootView: Self.box(drafts))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        await Self.settle(host)
        let empty = host.fittingSize.height
        #expect(empty > 70)

        drafts.draft(for: "a").text = "one\ntwo\nthree"
        await Self.settle(host)
        let three = host.fittingSize.height
        #expect(three > empty)

        drafts.draft(for: "a").text = Array(repeating: "line", count: 30).joined(separator: "\n")
        await Self.settle(host)
        let thirty = host.fittingSize.height
        #expect(thirty > three)
        #expect(thirty - empty <= ComposerTextView.lineHeight * 7 + 1)
        window.close()
    }

    @Test func attachmentsAndNoticeLayOut() {
        let drafts = ComposerDrafts()
        let draft = drafts.draft(for: "a")
        draft.append([
            Attachment(kind: .image, name: "shot.png", mediaType: "image/png", fileURL: nil, data: nil),
            Attachment(kind: .document, name: "spec.pdf", mediaType: "application/pdf", fileURL: nil, data: nil),
            Attachment(kind: .file, name: "notes.md", mediaType: nil, fileURL: nil, data: nil),
        ])
        draft.show("big.heic can't be read.")
        let host = NSHostingView(rootView: Self.box(drafts))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height > 120)
    }

    @Test func commandListLaysOut() {
        let tabs = SlashTabs(ReportedClaudeCatalog.catalog.commands)
        let host = NSHostingView(rootView: SlashCommandList(tabs: tabs) { _ in })
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width == 320)
        #expect(host.fittingSize.height > 100)
    }

    /// The message box of a new session is in the middle, with less room above it.
    @Test func theCommandListKeepsToTheRoomThereIs() {
        let tabs = SlashTabs(ReportedClaudeCatalog.catalog.commands)
        func height(room: CGFloat) -> CGFloat {
            let host = NSHostingView(rootView: SlashCommandList(tabs: tabs) { _ in }.environment(\.menuRoom, room))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        #expect(height(room: .infinity) > 300)
        #expect(height(room: 260) <= 260 && height(room: 260) > 150)
    }

    // MARK: - Keys

    private final class Log {
        var routes: [CommandRoute] = []
        var keys: [ApprovalKey] = []
    }

    private static func show(_ view: some View) async -> (NSWindow, NSTextView) {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        await settle(host)
        return (window, textView(in: host)!)
    }

    private static func textView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap(textView(in:)).first
    }

    /// As typed in place of the whole text; only typing opens the list.
    private static func type(_ text: String, over textView: NSTextView) {
        textView.insertText(text, replacementRange: NSRange(location: 0, length: textView.string.utf16.count))
    }

    private static func press(_ selector: Selector, in textView: NSTextView) async {
        textView.doCommand(by: selector)
        await settle(textView)
    }

    @Test func typingGoesToTheShownSessionsDraft() async {
        let drafts = ComposerDrafts()
        let controller = Self.controller()
        let host = NSHostingView(rootView: Self.box(drafts, key: "a", controller: controller))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        await Self.settle(host)
        let none = NSRange(location: NSNotFound, length: 0)
        Self.textView(in: host)!.insertText("for a", replacementRange: none)
        host.rootView = Self.box(drafts, key: "b", controller: controller)
        await Self.settle(host)
        #expect(Self.textView(in: host)!.string.isEmpty)
        Self.textView(in: host)!.insertText("for b", replacementRange: none)
        await Self.settle(host)
        #expect(drafts.draft(for: "a").text == "for a")
        #expect(drafts.draft(for: "b").text == "for b")
        host.rootView = Self.box(drafts, key: "a", controller: controller)
        await Self.settle(host)
        #expect(Self.textView(in: host)!.string == "for a")
        window.close()
    }

    @Test func returnRoutesACommandAndClearsTheText() async {
        let drafts = ComposerDrafts()
        let log = Log()
        let (window, textView) = await Self.show(Self.box(drafts) { log.routes.append($0) })
        drafts.draft(for: "a").text = "/model  sonnet "
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        #expect(log.routes == [.setModel("sonnet")])
        #expect(drafts.draft(for: "a").text.isEmpty)
        window.close()
    }

    @Test func returnSendsTheTextAndClearsTheDraft() async {
        let drafts = ComposerDrafts()
        let log = Log()
        let controller = Self.controller()
        let (window, textView) = await Self.show(Self.box(drafts, controller: controller) { log.routes.append($0) })
        drafts.draft(for: "a").text = "  /compact focus on tests\n"
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        #expect(log.routes == [.send])
        #expect(drafts.draft(for: "a").text.isEmpty)
        let sent = controller.model.items.compactMap { item -> UserMessage? in
            if case .user(let message) = item { return message }
            return nil
        }
        #expect(sent.map(\.text) == ["/compact focus on tests"])
        await controller.close()
        window.close()
    }

    // MARK: - Send and Stop

    private static func commandPeriod(in window: NSWindow) -> Bool {
        window.performKeyEquivalent(with: NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: ".", charactersIgnoringModifiers: ".",
            isARepeat: false, keyCode: 47)!)
    }

    @Test func sendAndStopAreOneButton() async throws {
        let drafts = ComposerDrafts()
        let controller = Self.controller()
        let (window, _) = await Self.show(Self.box(drafts, controller: controller))
        defer { window.close() }
        let content = try #require(window.contentView)
        drafts.draft(for: "a").text = "hello"
        await Self.settle(content)
        let send = try #require(try await AccessibilityText.button("Send", in: content))
        controller.model.apply(.turnStarted(.agent))
        await Self.settle(content)
        #expect(!Self.commandPeriod(in: window))
        #expect(drafts.draft(for: "a").text == "hello")

        drafts.draft(for: "a").text = ""
        await Self.settle(content)
        let stop = try #require(try await AccessibilityText.button("Stop", in: content))
        #expect(stop === send)
        #expect(Self.commandPeriod(in: window))
    }

    @Test func commandPeriodNeverSendsADraftTypedJustBefore() async throws {
        let drafts = ComposerDrafts()
        let log = Log()
        let controller = Self.controller()
        let (window, _) = await Self.show(Self.box(drafts, controller: controller) { log.routes.append($0) })
        defer { window.close() }
        controller.model.apply(.turnStarted(.agent))
        await Self.settle(try #require(window.contentView))
        drafts.draft(for: "a").text = "half a thought"
        _ = Self.commandPeriod(in: window)
        #expect(log.routes.isEmpty)
        #expect(drafts.draft(for: "a").text == "half a thought")
        await controller.close()
    }

    @Test func aClickDoesWhatTheButtonSaysByThen() async throws {
        let drafts = ComposerDrafts()
        let log = Log()
        let controller = Self.controller()
        let (window, _) = await Self.show(Self.box(drafts, controller: controller) { log.routes.append($0) })
        defer { window.close() }
        let content = try #require(window.contentView)
        controller.model.apply(.turnStarted(.agent))
        await Self.settle(content)
        let stop = try #require(try await AccessibilityText.button("Stop", in: content))
        drafts.draft(for: "a").text = "typed a moment before the click"
        AccessibilityText.press(stop)
        #expect(log.routes == [.send])
        await controller.close()
    }

    @Test func aHeldReturnSendsNothing() async {
        let drafts = ComposerDrafts()
        let draft = drafts.draft(for: "a")
        let log = Log()
        let controller = Self.controller()
        let box = MessageBox(controller: controller, catalog: ReportedClaudeCatalog.catalog,
                             intake: AttachmentIntake(store: FileManager.default.temporaryDirectory),
                             drafts: drafts, draftKey: "a", onRoute: { log.routes.append($0) },
                             onExtraFolder: { _ in }) {
            ComposerBar(folderName: "Shuttle", modeName: "Manual", modelName: "Opus 5.5")
        }
        for text in ["half a thought", "/compact ", "/cle"] {
            draft.typed(text, selection: NSRange(location: text.utf16.count, length: 0))
            #expect(box.handle(.send, isRepeat: true))
            #expect(draft.text == text)
        }
        #expect(log.routes.isEmpty)

        draft.text = "a whole thought"
        #expect(box.handle(.send, isRepeat: false))
        #expect(log.routes == [.send])
        #expect(draft.text.isEmpty)
        await controller.close()
    }

    @Test func aMessageWaitsForAFolderButCommandsDoNot() async {
        let drafts = ComposerDrafts()
        let draft = drafts.draft(for: "a")
        let log = Log()
        var asked = 0
        let controller = Self.controller()
        let box = MessageBox(controller: controller, catalog: ReportedClaudeCatalog.catalog,
                             intake: AttachmentIntake(store: FileManager.default.temporaryDirectory),
                             drafts: drafts, draftKey: "a", onNeedsFolder: { asked += 1 },
                             onRoute: { log.routes.append($0) }, onExtraFolder: { _ in }, plus: { EmptyView() }) {
            ComposerBar(folderName: "Shuttle", modeName: "Manual", modelName: "Opus 5.5")
        }
        draft.text = "a whole thought"
        #expect(box.handle(.send, isRepeat: false))
        #expect(asked == 1 && log.routes.isEmpty)
        #expect(draft.text == "a whole thought")
        #expect(!controller.model.hasItems)

        draft.text = "/model sonnet "
        #expect(box.handle(.send, isRepeat: false))
        #expect(asked == 1 && log.routes == [.setModel("sonnet")])
        await controller.close()
    }

    @Test func returnCompletesAHintedCommandWithASpace() async {
        let drafts = ComposerDrafts()
        let log = Log()
        let (window, textView) = await Self.show(Self.box(drafts) { log.routes.append($0) })
        Self.type("/compa", over: textView)
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        #expect(drafts.draft(for: "a").text == "/compact ")
        #expect(log.routes.isEmpty)
        window.close()
    }

    @Test func aClickedCommandOnlyFillsTheBox() async throws {
        let drafts = ComposerDrafts()
        let log = Log()
        let (window, textView) = await Self.show(Self.box(drafts) { log.routes.append($0) }
            .frame(height: 400, alignment: .bottom))
        defer { window.close() }
        window.orderFront(nil)
        Self.type("/cle", over: textView)
        await Self.settle(textView)
        let isRow = { (text: String) in text.hasPrefix("/clear") }
        let texts = try await AccessibilityText.read(in: window.contentView!) { $0.contains(where: isRow) }
        try await AccessibilityText.click(try #require(texts.first(where: isRow)), in: window)
        await Self.settle(textView)
        #expect(drafts.draft(for: "a").text == "/clear ")
        #expect(log.routes.isEmpty)
    }

    @Test func tabAndRightArrowOnlyComplete() async {
        let drafts = ComposerDrafts()
        let log = Log()
        let (window, textView) = await Self.show(Self.box(drafts) { log.routes.append($0) })
        Self.type("/cle", over: textView)
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.insertTab(_:)), in: textView)
        #expect(drafts.draft(for: "a").text == "/clear ")
        Self.type("/compa", over: textView)
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.moveRight(_:)), in: textView)
        #expect(drafts.draft(for: "a").text == "/compact ")
        Self.type("/us", over: textView)
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.moveRight(_:)), in: textView)
        #expect(drafts.draft(for: "a").text == "/usage ")
        #expect(log.routes.isEmpty)
        window.close()
    }

    @Test func arrowsMoveTheCompletionAndEscapeClosesIt() async {
        let drafts = ComposerDrafts()
        let log = Log()
        let (window, textView) = await Self.show(Self.box(drafts) { log.routes.append($0) })
        Self.type("/co", over: textView)
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.moveDown(_:)), in: textView)
        await Self.press(#selector(NSResponder.moveDown(_:)), in: textView)
        await Self.press(#selector(NSResponder.insertTab(_:)), in: textView)
        #expect(drafts.draft(for: "a").text == "/config ")
        #expect(log.routes.isEmpty)
        Self.type("/model", over: textView)
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.cancelOperation(_:)), in: textView)
        await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        #expect(log.routes.last == .openModelPicker)
        window.close()
    }

    @Test func theFirstPrefixMatchIsPickedAcrossSections() async {
        func command(_ name: String, _ group: ShuttleCore.CommandGroup) -> SlashCommand {
            SlashCommand(name: name, summary: "", argumentHint: nil, aliases: [], isAvailable: true, group: group)
        }
        let catalog = EngineCatalog(current: [], more: [], commands: [command("commit", .skill),
                                                                      command("recount", .command)])
        let drafts = ComposerDrafts()
        let view = MessageBox(controller: Self.controller(), catalog: catalog,
                              intake: AttachmentIntake(store: FileManager.default.temporaryDirectory),
                              drafts: drafts, draftKey: "a", onRoute: { _ in }, onExtraFolder: { _ in }) {
            ComposerBar(folderName: "Shuttle", modeName: "Manual", modelName: "Opus 5.5")
        }
        let (window, textView) = await Self.show(view.frame(width: 680))
        defer { window.close() }
        for (moves, picked) in [(0, "/commit "), (1, "/recount "), (2, "/commit ")] {
            Self.type("/co", over: textView)
            await Self.settle(textView)
            for _ in 0..<moves { await Self.press(#selector(NSResponder.moveDown(_:)), in: textView) }
            await Self.press(#selector(NSResponder.insertTab(_:)), in: textView)
            #expect(drafts.draft(for: "a").text == picked)
        }
    }

    @Test func aClickedTabKeepsTheTextAndItsRowsAreTheOnesPicked() async throws {
        func command(_ name: String, _ group: ShuttleCore.CommandGroup) -> SlashCommand {
            SlashCommand(name: name, summary: "", argumentHint: "x", aliases: [], isAvailable: true, group: group)
        }
        let catalog = EngineCatalog(current: [], more: [], commands: [
            command("compact", .command), command("config", .command), command("commit", .skill),
            command("cook", .skill), command("team:code", .plugin),
        ])
        let drafts = ComposerDrafts()
        let (window, textView) = await Self.show(Self.box(drafts, catalog: catalog)
            .frame(height: 400, alignment: .bottom))
        defer { window.close() }
        window.orderFront(nil)

        Self.type("/", over: textView)
        await Self.settle(textView)
        try await AccessibilityText.click("Skills, 2", in: window)
        await Self.settle(textView)
        #expect(window.firstResponder === textView)
        #expect(drafts.draft(for: "a").openToken != nil)
        await Self.press(#selector(NSResponder.moveDown(_:)), in: textView)
        await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        #expect(drafts.draft(for: "a").text == "/cook ")

        Self.type("/", over: textView)
        await Self.settle(textView)
        try await AccessibilityText.click("Skills, 2", in: window)
        Self.type("/con", over: textView)
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        #expect(drafts.draft(for: "a").text == "/config ")
    }

    /// At the smallest window's height, which leaves the thread its least.
    @Test func theTabsStayInsideASmallWindow() async throws {
        let catalog = EngineCatalog(current: [], more: [], commands: (1...60).map {
            SlashCommand(name: "c\($0)", summary: "x", argumentHint: nil, aliases: [], isAvailable: true,
                         group: $0 <= 40 ? .skill : .plugin)
        })
        let drafts = ComposerDrafts()
        drafts.draft(for: "a").append([Attachment(kind: .file, name: "notes.md", mediaType: nil, fileURL: nil,
                                                  data: nil)])
        let (window, textView) = await Self.show(SessionLayout(content: .none) {
            Color.clear
        } composer: {
            Self.box(drafts, catalog: catalog)
        } panel: {
            EmptyView()
        }.frame(width: 680, height: 520))
        defer { window.close() }
        window.setContentSize(NSSize(width: 680, height: 520))
        window.orderFront(nil)
        Self.type(Array(repeating: "line", count: 7).joined(separator: "\n") + "\n/", over: textView)
        await Self.settle(textView)
        let tab = try #require(try await AccessibilityText.frames(in: window.contentView!) { $0.contains("Skills, 40") }
            .first { $0.text == "Skills, 40" }).frame
        #expect(tab.maxY <= window.convertToScreen(window.contentView!.frame).maxY)
    }

    @Test func commandsTheSessionsCatalogDroppedStillRoute() async {
        var mapper = ClaudeEventMapper()
        _ = mapper.initialized([
            "models": [["value": "opus", "resolvedModel": "claude-opus-5-5"]],
            "commands": [["name": "clear"], ["name": "model"], ["name": "fast"], ["name": "compact"]],
        ])
        let line = #"{"type":"system","subtype":"init","session_id":"s1","slash_commands":["compact","plug:clear"]}"#
        let catalog = mapper.map(line: Data(line.utf8)).compactMap { event -> EngineCatalog? in
            if case let .catalog(catalog) = event { catalog } else { nil }
        }.first
        #expect(catalog?.commands.contains { $0.name == "clear" } == false)
        let drafts = ComposerDrafts()
        let log = Log()
        let controller = Self.controller()
        let view = MessageBox(controller: controller, catalog: catalog ?? .empty,
                              intake: AttachmentIntake(store: FileManager.default.temporaryDirectory),
                              drafts: drafts, draftKey: "a", onRoute: { log.routes.append($0) },
                              onExtraFolder: { _ in }) {
            ComposerBar(folderName: "Shuttle", modeName: "Manual", modelName: "Opus 5.5")
        }
        let (window, textView) = await Self.show(view.frame(width: 680))
        for text in ["/clear", "/model", "/fast"] {
            Self.type(text, over: textView)
            await Self.settle(textView)
            await Self.press(#selector(NSResponder.cancelOperation(_:)), in: textView)
            await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        }
        #expect(log.routes == [.newSession, .openModelPicker, .toggleFast])
        await controller.close()
        window.close()
    }

    /// Without a folder the box's catalog lists no command for it; a typed one must still not reach the agent.
    @Test(arguments: [ReportedClaudeCatalog.catalog, .empty]) func aTypedAddFolderStillRoutes(catalog: EngineCatalog)
        async {
        let drafts = ComposerDrafts()
        let log = Log()
        let view = Self.box(drafts, catalog: catalog.withoutFolderCommands) { log.routes.append($0) }
        let (window, textView) = await Self.show(view)
        Self.type("/add-dir", over: textView)
        await Self.settle(textView)
        #expect(SlashCompletion.matches(for: SlashToken.at(textView.selectedRange(), in: textView.string)!,
                                        in: catalog.withoutFolderCommands.commands).isEmpty)
        await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        #expect(log.routes == [.addFolder])
        window.close()
    }

    @Test func aFolderPathBringsTheFocusBackToTheBox() async {
        let drafts = ComposerDrafts()
        let (window, textView) = await Self.show(Self.box(drafts))
        drafts.draft(for: "a").text = "Save it in"
        await Self.settle(textView)
        for path in ["/work/one", "/work/two"] {
            window.makeFirstResponder(nil)
            #expect(window.firstResponder !== textView)
            drafts.draft(for: "a").insert(folder: URL(fileURLWithPath: path, isDirectory: true))
            await Self.settle(textView)
            #expect(window.firstResponder === textView)
        }
        #expect(textView.string == "Save it in /work/one /work/two")
        #expect(textView.selectedRange() == NSRange(location: 30, length: 0))
        window.close()
    }

    @Test func anEmptyBoxHandsKeysToTheCard() async {
        let drafts = ComposerDrafts()
        let router = ApprovalKeyRouter(settleTime: .zero)
        let log = Log()
        router.attach("card") { key in
            log.keys.append(key)
            return true
        }
        let (window, textView) = await Self.show(Self.box(drafts, keys: router) { log.routes.append($0) })
        await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        await Self.press(#selector(NSResponder.cancelOperation(_:)), in: textView)
        drafts.draft(for: "a").text = "/help"
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        #expect(log.keys == [.confirm, .cancel])
        #expect(log.routes == [.openCommandList])
        window.close()
    }

    @Test func aNumberedListStartedAsACardAppearsIsTyped() async {
        let drafts = ComposerDrafts()
        var now = ContinuousClock.now
        let router = ApprovalKeyRouter(now: { now })
        let log = Log()
        router.attach("card") { key in
            log.keys.append(key)
            return true
        }
        let (window, textView) = await Self.show(Self.box(drafts, keys: router))
        now += .milliseconds(500)
        textView.keyDown(with: Self.keyEvent("1", code: 18, in: window))
        now += .seconds(1)
        textView.keyDown(with: Self.keyEvent(".", code: 47, in: window))
        textView.keyDown(with: Self.keyEvent("2", code: 19, in: window))
        #expect(log.keys.isEmpty)
        #expect(drafts.draft(for: "a").text == "1.2")
        window.close()
    }

    @Test func aDigitHeldSinceACardTypesNothing() async {
        let drafts = ComposerDrafts()
        let router = ApprovalKeyRouter(settleTime: .zero)
        let log = Log()
        router.attach("card") { key in
            log.keys.append(key)
            router.detach("card")
            return true
        }
        let (window, textView) = await Self.show(Self.box(drafts, keys: router))
        func press(isRepeat: Bool = false) {
            textView.keyDown(with: Self.keyEvent("1", code: 18, in: window, isRepeat: isRepeat))
        }
        press()
        press(isRepeat: true)
        press(isRepeat: true)
        #expect(log.keys == [.digit(1)])
        #expect(drafts.draft(for: "a").text.isEmpty)

        textView.keyUp(with: Self.keyEvent("1", code: 18, in: window, type: .keyUp))
        press()
        press(isRepeat: true)
        press(isRepeat: true)
        #expect(log.keys == [.digit(1)])
        #expect(drafts.draft(for: "a").text == "111")
        window.close()
    }

    // MARK: - Completion list placement

    private final class Frames {
        var base: CGRect = .zero
        var popup: CGRect = .zero
    }

    @Test func popupOpensAboveItsView() async {
        let frames = Frames()
        let view = VStack {
            Spacer()
            Color.blue
                .frame(height: 80)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frames.base = $0 }
                .opensAbove(gap: 6) {
                    if frames.base.height >= 0 {
                        SlashCompletionList(tabs: SlashTabs(Array(ReportedClaudeCatalog.catalog.commands.prefix(8))),
                                            selection: 0) { _ in }
                            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frames.popup = $0 }
                    }
                }
        }
        .frame(width: 600, height: 700)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 200, y: 100, width: 600, height: 700), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        await Self.settle(host)
        #expect(frames.base.minY > 600)
        #expect(frames.popup.height > 200)
        #expect(frames.popup.width == frames.base.width)
        #expect(abs(frames.popup.maxY - (frames.base.minY - 6)) < 0.5)
        window.close()
    }

    // MARK: - /model from the box changes the chip's model

    /// A CLI that answers every control request; `set_model` reports Sonnet's full id, as the CLI does.
    private static func controlCLI() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("claude")
        try #"""
        #!/bin/sh
        while IFS= read -r line; do
            case "$line" in *'"control_request"'*) ;; *) continue ;; esac
            id=$(printf '%s\n' "$line" | sed -n 's/.*"request_id":"\([^"]*\)".*/\1/p')
            case "$line" in
                *'"subtype":"set_model"'*) payload='{"model":"claude-sonnet-5-5"}' ;;
                *) payload='{}' ;;
            esac
            printf '%s\n' "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$id\",\"response\":$payload}}"
        done
        """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    /// The chip's model, as MainWindow's `ModelChip` reads it.
    private static func chipModel(_ controller: SessionController) -> String? {
        let catalog = ReportedClaudeCatalog.catalog
        return ModelMenuItems(groups: [ModelGroup(engine: .claude, title: "Claude", current: catalog.current)],
                              current: controller.model.model ?? controller.request.model, engine: .claude,
                              isLocked: false)
            .currentModel?.id
    }

    /// Types `text` and Return as key events into the box, then hands the route to the controller as MainWindow does.
    private static func typeModelCommand(_ controller: SessionController) async throws {
        let drafts = ComposerDrafts()
        let log = Log()
        let (window, textView) = await Self.show(Self.box(drafts, controller: controller) { route in
            log.routes.append(route)
            if case .setModel(let value) = route { Task { await controller.setModel(value) } }
        })
        defer { window.close() }
        window.makeFirstResponder(textView)
        for character in "/model sonnet" {
            let text = String(character)
            textView.keyDown(with: NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0)!)
            await Self.settle(textView)
        }
        textView.keyDown(with: NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        await Self.settle(textView)
        #expect(log.routes == [.setModel("sonnet")])
        #expect(drafts.draft(for: "a").text.isEmpty)
    }

    private static func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    @Test func modelCommandChangesTheChipBeforeTheSessionOpens() async throws {
        let controller = Self.controller()
        #expect(Self.chipModel(controller) == nil)
        try await Self.typeModelCommand(controller)
        await Self.waitUntil { Self.chipModel(controller) == "sonnet" }
        #expect(Self.chipModel(controller) == "sonnet")
        #expect(controller.request.model == "sonnet")
        await controller.close()
    }

    @Test func modelCommandChangesTheChipOfAnOpenSession() async throws {
        let engine = ClaudeEngine(executableOverride: try Self.controlCLI(),
                                  projectsRoot: URL(fileURLWithPath: "/nonexistent"),
                                  tasksRoot: URL(fileURLWithPath: "/nonexistent"))
        let controller = SessionController(engine: engine,
                                           request: SessionRequest(folder: FileManager.default.temporaryDirectory,
                                                                   model: "haiku"))
        await controller.start()
        #expect(controller.model.lastError == nil)
        #expect(Self.chipModel(controller) == "haiku")
        try await Self.typeModelCommand(controller)
        await Self.waitUntil { Self.chipModel(controller) == "sonnet" }
        #expect(Self.chipModel(controller) == "sonnet")
        #expect(controller.model.model == "claude-sonnet-5-5")
        #expect(controller.model.lastError == nil)
        await controller.close()
    }
}

// MARK: - Sending from a closed, disabled or loading box

private final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }
}

/// An image provider whose bytes arrive only when the test calls `release`, as a promised drag does.
private final class HeldImageProvider: @unchecked Sendable {
    typealias Completion = @Sendable (Data?, (any Error)?) -> Void

    private final class Pending: @unchecked Sendable {
        let completion = Mutex<Completion?>(nil)
    }

    let provider = NSItemProvider()
    private let pending = Pending()

    init() {
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) {
            [pending] completion in
            pending.completion.withLock { $0 = completion }
            return nil
        }
    }

    var isLoading: Bool { pending.completion.withLock { $0 != nil } }

    func release(_ data: Data) {
        let completion = pending.completion.withLock { held in
            defer { held = nil }
            return held
        }
        completion?(data, nil)
    }
}

extension MessageBoxSmokeTests {
    fileprivate static var png: Data {
        let image = NSImage(size: NSSize(width: 40, height: 30), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        return NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
    }

    private static func temporaryFolder(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("shuttle-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func keyEvent(_ characters: String, code: UInt16, in window: NSWindow,
                                 type: NSEvent.EventType = .keyDown, isRepeat: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: isRepeat, keyCode: code)!
    }

    private static func userMessages(_ controller: SessionController) -> [UserMessage] {
        controller.model.items.compactMap { item -> UserMessage? in
            if case .user(let message) = item { return message }
            return nil
        }
    }

    @Test func attachmentSendSurvivesSwitchingAwayFromAHistorySession() async throws {
        let folder = try Self.temporaryFolder("project")
        let root = try Self.temporaryFolder("history")
        let storage = try Self.temporaryFolder("storage")
        let id = UUID().uuidString.lowercased()
        let directory = root.appendingPathComponent(ClaudeProjectDirectory.candidateName(for: folder))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let line = #"{"type":"user","uuid":"\#(UUID().uuidString.lowercased())","sessionId":"\#(id)","cwd":"\#(folder.standardizedFileURL.path)","timestamp":"2026-12-19T20:28:40.352Z","message":{"role":"user","content":"earlier"}}"#
        try Data((line + "\n").utf8).write(to: directory.appendingPathComponent("\(id).jsonl"))
        let image = folder.appendingPathComponent("shot.png")
        try Self.png.write(to: image)

        let engine = ClaudeEngine(executableOverride: URL(fileURLWithPath: "/usr/bin/false"), projectsRoot: root,
                                  tasksRoot: root.appendingPathComponent("no-tasks", isDirectory: true),
                                  desktopSessionsRoot: root.appendingPathComponent("no-desktop", isDirectory: true))
        let workspace = Workspace(engines: [engine], storage: storage)
        let project = workspace.addProject(folder)
        let ref = SessionRef(engine: .claude, sessionID: id, projectID: project.id)
        workspace.selection = ref
        let controller = await workspace.controller(for: ref)
        #expect(Self.userMessages(controller).map(\.text) == ["earlier"])

        let drafts = ComposerDrafts()
        let draft = drafts.draft(for: id)
        let intake = AttachmentIntake(store: storage)
        draft.text = "look"
        await draft.add(fileURLs: [image], intake: intake, onExtraFolder: { _ in })
        #expect(draft.attachments.count == 1)
        let box = MessageBox(controller: controller, catalog: ReportedClaudeCatalog.catalog, intake: intake,
                             drafts: drafts, draftKey: id, onRoute: { _ in }, onExtraFolder: { _ in }) {
            ComposerBar(folderName: "Shuttle", modeName: "Manual", modelName: "Opus 5.5")
        }
        let (window, textView) = await Self.show(box.frame(width: 680))
        textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        workspace.selection = SessionRef(engine: .claude, sessionID: UUID().uuidString.lowercased(),
                                         projectID: project.id)
        await Self.waitUntil { !draft.isSending }
        await Self.settle(textView)
        #expect(draft.text == "look")
        #expect(draft.attachments.count == 1)
        #expect(Self.userMessages(controller).map(\.text) == ["earlier"])
        window.close()
    }

    @Test func aDisabledBoxTakesNoKeysAndSendsNothing() async {
        _ = NSApplication.shared
        let drafts = ComposerDrafts()
        let log = Log()
        let controller = Self.controller()
        await controller.close()
        #expect(!controller.canSend)
        drafts.draft(for: "a").text = "hello"
        let window = KeyWindow(contentRect: NSRect(x: 200, y: 100, width: 680, height: 400), styleMask: [.titled],
                               backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Self.box(drafts, controller: controller) { log.routes.append($0) }
            .disabled(true))
        window.makeKeyAndOrderFront(nil)
        await Self.settle(window.contentView!)
        window.sendEvent(Self.keyEvent("x", code: 7, in: window))
        window.sendEvent(Self.keyEvent("\r", code: 36, in: window))
        await Self.settle(window.contentView!)
        #expect(drafts.draft(for: "a").text == "hello")
        #expect(log.routes.isEmpty)
        #expect(Self.userMessages(controller).isEmpty)
        window.close()
    }

    @Test func returnRoutesTheClearAliasesBeforeAnySessionReports() async {
        let drafts = ComposerDrafts()
        let log = Log()
        let (window, textView) = await Self.show(Self.box(drafts) { log.routes.append($0) })
        for text in ["/reset", "/new"] {
            drafts.draft(for: "a").text = text
            await Self.settle(textView)
            await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        }
        #expect(log.routes == [.newSession, .newSession])
        window.close()
    }

    @Test func sendWaitsForADropStillLoading() async throws {
        let drafts = ComposerDrafts()
        let log = Log()
        let controller = Self.controller()
        let box = MessageBox(controller: controller, catalog: ReportedClaudeCatalog.catalog,
                             intake: AttachmentIntake(store: try Self.temporaryFolder("drop")), drafts: drafts,
                             draftKey: "a", onRoute: { log.routes.append($0) }, onExtraFolder: { _ in }) {
            ComposerBar(folderName: "Shuttle", modeName: "Manual", modelName: "Opus 5.5")
        }
        let (window, textView) = await Self.show(box.frame(width: 680))
        let draft = drafts.draft(for: "a")
        draft.text = "look"
        await Self.settle(textView)
        let dropped = HeldImageProvider()
        #expect(box.drop([dropped.provider]))
        await Self.waitUntil { dropped.isLoading }
        await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        #expect(log.routes.isEmpty)
        #expect(Self.userMessages(controller).isEmpty)
        dropped.release(Self.png)
        await Self.waitUntil { draft.attachments.count == 1 }
        #expect(draft.text == "look")
        #expect(draft.attachments.count == 1)
        await controller.close()
        window.close()
    }
}

// MARK: - The command list anywhere in the text

extension MessageBoxSmokeTests {
    private static let skills: EngineCatalog = {
        func command(_ name: String, _ group: ShuttleCore.CommandGroup, hint: String? = nil,
                     action: CommandAction? = nil) -> SlashCommand {
            SlashCommand(name: name, summary: "", argumentHint: hint, aliases: [], isAvailable: true, action: action,
                         group: group)
        }
        return EngineCatalog(current: [], more: [], commands: [
            command("compact", .command, hint: "[instructions]"), command("clear", .command, action: .newSession),
            command("tools:lint", .plugin), command("review-helper", .skill), command("tidy", .skill),
            command("claude-api", .skill), command("transitions-dev", .skill), command("update-config", .skill),
            command("tidy-up", .skill, hint: "<folder>"),
        ])
    }()

    /// The box in a window, driven by key events. Typing reaches the draft at once; what the draft changes takes a
    /// layout pass to reach the text view.
    @MainActor private final class Typist {
        let drafts = ComposerDrafts()
        let log = Log()
        let controller = MessageBoxSmokeTests.controller()
        let window: NSWindow
        let textView: NSTextView

        var draft: ComposerDraft { drafts.draft(for: "a") }

        /// The messages sent, once there are `count`: a send leaves the box in a task.
        func sent(_ count: Int = 1) async -> [String] {
            await MessageBoxSmokeTests.waitUntil { MessageBoxSmokeTests.userMessages(controller).count >= count }
            return MessageBoxSmokeTests.userMessages(controller).map(\.text)
        }

        init() {
            let log = log
            let view = MessageBox(controller: controller, catalog: MessageBoxSmokeTests.skills,
                                  intake: AttachmentIntake(store: FileManager.default.temporaryDirectory),
                                  drafts: drafts, draftKey: "a", onRoute: { log.routes.append($0) },
                                  onExtraFolder: { _ in }) {
                ComposerBar(folderName: "Shuttle", modeName: "Manual", modelName: "Opus 5.5")
            }
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: view.frame(width: 680))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            textView = MessageBoxSmokeTests.textView(in: host)!
            window.makeFirstResponder(textView)
        }

        func press(_ characters: String, code: UInt16 = 0) {
            textView.keyDown(with: MessageBoxSmokeTests.keyEvent(characters, code: code, in: window))
        }

        func type(_ text: String) {
            for character in text { press(String(character)) }
        }

        func enter() { press("\r", code: 36) }
        func tab() { press("\t", code: 48) }
        func escape() { press("\u{1B}", code: 53) }
        func left() { press("\u{F702}", code: 123) }
        func down() { press("\u{F701}", code: 125) }
        func right() { press("\u{F703}", code: 124) }
        func delete() { press("\u{7F}", code: 51) }

        /// Undo groups by pass of the run loop, which separates two key presses.
        func passRunLoop() { RunLoop.main.run(mode: .default, before: .now) }

        func waitUntil(_ condition: () -> Bool) async {
            for _ in 0..<200 where !condition() {
                window.contentView?.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }

        /// The text with "|" at the cursor, once the text view shows what the draft holds.
        func shown() async -> String {
            await waitUntil { textView.string == draft.text && textView.selectedRange() == draft.selection }
            return (textView.string as NSString).replacingCharacters(in: textView.selectedRange(), with: "|")
        }

        /// The colored stretches of the text view's text.
        var colored: [String] {
            guard let storage = textView.textStorage else { return [] }
            var found: [String] = []
            storage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: storage.length)) {
                color, range, _ in
                if color as? NSColor == ComposerTextView.skillColor {
                    found.append((storage.string as NSString).substring(with: range))
                }
            }
            return found
        }

        func close() async {
            window.close()
            await controller.close()
        }
    }

    @Test func aDigitHeldSinceAMenuTypesNothing() async {
        let box = Typist()
        func key(_ type: NSEvent.EventType, code: UInt16 = 18, isRepeat: Bool = false) {
            let event = Self.keyEvent(code == 18 ? "1" : "2", code: code, in: box.window, type: type,
                                      isRepeat: isRepeat)
            if type == .keyUp { box.textView.keyUp(with: event) } else { box.textView.keyDown(with: event) }
        }
        key(.keyDown, isRepeat: true)
        key(.keyDown, isRepeat: true)
        #expect(await box.shown() == "|")

        key(.keyUp)
        key(.keyDown)
        key(.keyDown, isRepeat: true)
        #expect(await box.shown() == "11|")

        key(.keyDown, code: 19)
        key(.keyUp)
        key(.keyDown, code: 19, isRepeat: true)
        #expect(await box.shown() == "1122|")

        key(.keyUp, code: 19)
        key(.keyDown, code: 19, isRepeat: true)
        #expect(await box.shown() == "1122|")
        await box.close()
    }

    @Test func returnPicksInMidSentenceWithoutSending() async {
        let box = Typist()
        box.type("fix this /rev")
        box.enter()
        #expect(await box.shown() == "fix this /review-helper |")
        #expect(box.draft.openToken == nil)
        #expect(box.log.routes.isEmpty)
        box.enter()
        #expect(await box.sent() == ["fix this /review-helper"])
        await box.close()
    }

    @Test func typingOnAfterAPickKeepsTheNameApart() async {
        let box = Typist()
        box.type("fix this /rev")
        box.enter()
        _ = await box.shown()
        box.type("please")
        #expect(await box.shown() == "fix this /review-helper please|")
        #expect(box.colored == ["/review-helper"])
        let names = SkillMentions.find(in: box.draft.text, names: Self.skills.mentionableNames).map(\.name)
        #expect(names == ["review-helper"])
        box.enter()
        #expect(await box.sent() == ["fix this /review-helper please"])
        await box.close()
    }

    @Test(arguments: ["/compact", "/tidy", "/tidy-up", "/claude-api", "fix this /tidy", "run /tools:lint",
                      "fix this /tidy-up"])
    func returnPicksAFinishedNameBeforeItSends(text: String) async {
        let box = Typist()
        box.type(text)
        #expect(box.draft.openToken != nil)
        box.enter()
        #expect(await box.shown() == text + " |")
        #expect(box.log.routes.isEmpty)
        box.enter()
        #expect(box.log.routes == [.send])
        #expect(await box.sent() == [text])
        await box.close()
    }

    @Test func returnPicksAnotherRowThanTheFinishedName() async {
        let box = Typist()
        box.type("fix this /tidy")
        box.passRunLoop()
        box.down()
        box.enter()
        #expect(await box.shown() == "fix this /tidy-up |")
        #expect(box.log.routes.isEmpty)
        await box.close()
    }

    @Test func aFinishedNameInsideAWordIsStillPicked() async {
        let box = Typist()
        box.type("fix this")
        for _ in 0..<4 { box.left() }
        box.type("/tidy")
        box.enter()
        #expect(await box.shown() == "fix /tidy| this")
        #expect(box.log.routes.isEmpty)
        await box.close()
    }

    @Test func switchingSessionsClosesTheList() async {
        let drafts = ComposerDrafts()
        let controller = Self.controller()
        let host = NSHostingView(rootView: Self.box(drafts, key: "a", controller: controller))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let none = NSRange(location: NSNotFound, length: 0)
        window.makeFirstResponder(Self.textView(in: host))
        Self.textView(in: host)?.insertText("/co", replacementRange: none)
        let draft = drafts.draft(for: "a")
        #expect(draft.openToken != nil)
        for key in ["b", "a"] {
            host.rootView = Self.box(drafts, key: key, controller: controller)
            host.layoutSubtreeIfNeeded()
        }
        #expect(Self.textView(in: host)?.string == "/co")
        #expect(draft.openToken == nil)
        window.makeFirstResponder(Self.textView(in: host))
        Self.textView(in: host)?.insertText("m", replacementRange: none)
        #expect(draft.openToken?.query == "com")
        window.close()
        await controller.close()
    }

    @Test func returnAtTheStartPicksACommandWithoutArgumentsBeforeItRuns() async {
        let box = Typist()
        box.type("/cle")
        box.enter()
        #expect(await box.shown() == "/clear |")
        #expect(box.log.routes.isEmpty)
        box.enter()
        #expect(box.log.routes == [.newSession])
        #expect(await box.shown() == "|")

        box.type(" on tests")
        box.textView.setSelectedRange(NSRange(location: 0, length: 0))
        box.type("/tid")
        box.enter()
        #expect(await box.shown() == "/tidy| on tests")
        #expect(box.log.routes == [.newSession])
        await box.close()
    }

    @Test func returnSendsWhenNothingMatches() async {
        for text in ["look at /Users/chris/a and https://x.com/b", "open /Users/chris", "check /api",
                     "look in /dev", "edit /config"] {
            let box = Typist()
            box.type(text)
            box.enter()
            #expect(box.log.routes == [.send])
            #expect(await box.sent() == [text])
            #expect(await box.shown() == "|")
            await box.close()
        }
    }

    @Test func escapeKeepsTheListClosedForThatWord() async {
        let box = Typist()
        box.type("fix /re")
        #expect(box.draft.openToken?.query == "re")
        box.escape()
        #expect(box.draft.openToken == nil)
        box.type("v")
        #expect(box.draft.openToken == nil)
        box.type(" /ti")
        #expect(box.draft.openToken?.query == "ti")
        box.tab()
        #expect(await box.shown() == "fix /rev /tidy |")
        box.enter()
        #expect(await box.sent() == ["fix /rev /tidy"])
        await box.close()
    }

    @Test func rightArrowMovesTheCursorInMidText() async {
        let box = Typist()
        box.type("a  b")
        box.left()
        box.left()
        box.type("/ti")
        box.right()
        #expect(await box.shown() == "a /ti |b")
        box.type("x /ti")
        box.textView.setSelectedRange(NSRange(location: box.draft.text.utf16.count, length: 0))
        box.type(" /ti")
        box.right()
        #expect(await box.shown() == "a /ti x /tib /tidy |")
        await box.close()
    }

    @Test func knownSkillsAreColored() async {
        let box = Typist()
        box.type("👩‍💻 use /tid")
        #expect(box.colored.isEmpty)
        box.type("y")
        #expect(box.colored == ["/tidy"])
        box.type(", then /tools:lint")
        #expect(box.colored == ["/tidy", "/tools:lint"])
        box.type("x")
        #expect(box.colored == ["/tidy"])
        box.delete()
        box.type(" /compact")
        #expect(box.colored == ["/tidy", "/tools:lint"])
        #expect(box.draft.text == "👩‍💻 use /tidy, then /tools:lint /compact")

        box.textView.setSelectedRange(NSRange(location: 15, length: 0))
        #expect(box.textView.typingAttributes[.foregroundColor] as? NSColor == ComposerTextView.plainColor)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        box.textView.selectAll(nil)
        #expect(box.textView.writeSelection(to: board, types: box.textView.writablePasteboardTypes))
        #expect(board.string(forType: .string) == box.draft.text)
        #expect(board.data(forType: .rtf) == nil)
        await box.close()
    }

    @Test func pastedAndOutsideTextIsColoredAndKeepsTheCursor() async {
        let box = Typist()
        box.type("one two")
        box.textView.setSelectedRange(NSRange(location: 3, length: 0))
        box.draft.insert(Self.skills.commands[3])
        #expect(await box.shown() == "one /review-helper| two")
        #expect(box.colored == ["/review-helper"])
        box.type(" x")
        #expect(box.draft.text == "one /review-helper x two")
        #expect(box.colored == ["/review-helper"])

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString(" and /tidy", forType: .string)
        #expect(box.textView.readSelection(from: board, type: .string))
        #expect(await box.shown() == "one /review-helper x and /tidy| two")
        #expect(box.colored == ["/review-helper", "/tidy"])
        await box.close()
    }

    @Test func undoAfterAPickBringsBackWhatWasTyped() async throws {
        let box = Typist()
        box.type("fix /rev")
        box.passRunLoop()
        box.tab()
        #expect(await box.shown() == "fix /review-helper |")
        #expect(box.colored == ["/review-helper"])
        let undo = try #require(box.textView.undoManager)
        undo.undo()
        #expect(await box.shown() == "fix /rev|")
        #expect(box.draft.text == "fix /rev")
        #expect(box.colored.isEmpty)
        undo.redo()
        #expect(box.draft.text == "fix /review-helper ")
        #expect(box.colored == ["/review-helper"])
        while undo.canUndo { undo.undo() }
        #expect(box.draft.text.isEmpty)
        await box.close()
    }

    @Test func textBeingComposedIsLeftAlone() async {
        let box = Typist()
        let none = NSRange(location: NSNotFound, length: 0)
        box.type("use /tidy")
        box.textView.setMarkedText("、に /tidy", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        let height = box.window.contentView?.fittingSize.height ?? 0
        box.draft.show("A notice, so the box is updated.")
        await box.waitUntil { (box.window.contentView?.fittingSize.height ?? 0) > height }
        #expect((box.window.contentView?.fittingSize.height ?? 0) > height)
        #expect(box.textView.hasMarkedText())
        #expect(box.draft.text == "use /tidy")
        #expect(box.colored == ["/tidy"])
        box.textView.insertText(" 日 /tidy", replacementRange: none)
        #expect(!box.textView.hasMarkedText())
        #expect(box.draft.text == "use /tidy 日 /tidy")
        #expect(box.colored == ["/tidy", "/tidy"])
        await box.close()
    }

    @Test func theListOpensAtTheSlash() async throws {
        let box = Typist()
        func list(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll.documentView === box.textView ? nil : scroll }
            return view.subviews.lazy.compactMap(list(in:)).first
        }
        let root = try #require(box.window.contentView)
        box.type("fix this first, then /")
        await box.waitUntil { list(in: root) != nil }
        let shown = try #require(list(in: root))
        let slash = box.textView.firstRect(forCharacterRange: NSRange(location: 21, length: 1), actualRange: nil)
        let frame = shown.convert(shown.bounds, to: nil)
        #expect(abs(frame.minX - box.window.convertFromScreen(slash).minX) < 1)
        #expect(frame.width == SlashListLayout.width)
        box.escape()
        await box.waitUntil { list(in: root) == nil }
        #expect(list(in: root) == nil)
        await box.close()
    }
}
