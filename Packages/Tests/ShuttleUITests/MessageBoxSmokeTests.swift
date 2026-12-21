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
                            routes: @escaping (CommandRoute) -> Void = { _ in }) -> some View {
        MessageBox(controller: controller, catalog: ReportedClaudeCatalog.catalog,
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
        let host = NSHostingView(rootView: SlashCommandList(commands: ReportedClaudeCatalog.catalog.commands) { _ in })
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width == 320)
        #expect(host.fittingSize.height > 100)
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

    @Test func returnCompletesAHintedCommandWithASpace() async {
        let drafts = ComposerDrafts()
        let log = Log()
        let (window, textView) = await Self.show(Self.box(drafts) { log.routes.append($0) })
        drafts.draft(for: "a").text = "/compa"
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        #expect(drafts.draft(for: "a").text == "/compact ")
        #expect(log.routes.isEmpty)
        window.close()
    }

    @Test func returnRunsACommandWithoutAHint() async {
        let drafts = ComposerDrafts()
        let log = Log()
        let (window, textView) = await Self.show(Self.box(drafts) { log.routes.append($0) })
        drafts.draft(for: "a").text = "/cle"
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        #expect(log.routes == [.newSession])
        window.close()
    }

    @Test func tabAndRightArrowOnlyComplete() async {
        let drafts = ComposerDrafts()
        let log = Log()
        let (window, textView) = await Self.show(Self.box(drafts) { log.routes.append($0) })
        drafts.draft(for: "a").text = "/cle"
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.insertTab(_:)), in: textView)
        #expect(drafts.draft(for: "a").text == "/clear")
        drafts.draft(for: "a").text = "/compa"
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.moveRight(_:)), in: textView)
        #expect(drafts.draft(for: "a").text == "/compact ")
        drafts.draft(for: "a").text = "/us"
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.moveRight(_:)), in: textView)
        #expect(drafts.draft(for: "a").text == "/usage")
        #expect(log.routes.isEmpty)
        window.close()
    }

    @Test func arrowsMoveTheCompletionAndEscapeClosesIt() async {
        let drafts = ComposerDrafts()
        let log = Log()
        let (window, textView) = await Self.show(Self.box(drafts) { log.routes.append($0) })
        drafts.draft(for: "a").text = "/co"
        await Self.settle(textView)
        await Self.press(#selector(NSResponder.moveDown(_:)), in: textView)
        await Self.press(#selector(NSResponder.moveDown(_:)), in: textView)
        await Self.press(#selector(NSResponder.insertTab(_:)), in: textView)
        #expect(drafts.draft(for: "a").text == "/config ")
        #expect(log.routes.isEmpty)
        drafts.draft(for: "a").text = "/model"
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
        for (moves, picked) in [(0, "/commit"), (1, "/recount"), (2, "/commit")] {
            drafts.draft(for: "a").text = "/co"
            await Self.settle(textView)
            for _ in 0..<moves { await Self.press(#selector(NSResponder.moveDown(_:)), in: textView) }
            await Self.press(#selector(NSResponder.insertTab(_:)), in: textView)
            #expect(drafts.draft(for: "a").text == picked)
        }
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
            drafts.draft(for: "a").text = text
            await Self.settle(textView)
            await Self.press(#selector(NSResponder.cancelOperation(_:)), in: textView)
            await Self.press(#selector(NSResponder.insertNewline(_:)), in: textView)
        }
        #expect(log.routes == [.newSession, .openModelPicker, .toggleFast])
        await controller.close()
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
                        SlashCompletionList(commands: Array(ReportedClaudeCatalog.catalog.commands.prefix(8)),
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

    private static func keyEvent(_ characters: String, code: UInt16, in window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                         isARepeat: false, keyCode: code)!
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
                                  tasksRoot: root.appendingPathComponent("no-tasks", isDirectory: true))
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
