import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

private struct SavedSessions: AgentEngine {
    let texts: [String: String]

    var descriptor: EngineDescriptor {
        EngineDescriptor(id: EngineID(rawValue: "saved"), displayName: "Agent", cliName: "agent",
                         capabilities: EngineCapabilities(
                            acceptsInputMidTurn: false, canInterrupt: false, canStopTasks: false,
                            changesModelInPlace: false, changesEffortInPlace: false, canUndoFiles: false,
                            permissionModes: [], supportsFastMode: false, attachmentKinds: [],
                            addsFoldersInPlace: false), bundledCatalog: .empty)
    }
    func availability() async -> EngineAvailability { .missing(cliName: "agent") }
    func open(_ request: SessionRequest) async throws -> any LiveSession { throw CancellationError() }
    func sessions(in folders: [URL]) async throws -> [SessionSummary] {
        texts.keys.sorted().enumerated().map { index, id in
            SessionSummary(id: id, engine: descriptor.id, folder: folders[1], title: "Session \(id)",
                           updatedAt: Date(timeIntervalSince1970: TimeInterval(index)))
        }
    }
    func history(of sessionID: String, in folder: URL) async throws -> [HistoryEntry] {
        [.event(.assistantText(messageID: sessionID, text: texts[sessionID]!))]
    }
    func deleteSession(_ sessionID: String, in folder: URL) async throws {}
    func historyDirectories(for folder: URL) -> [URL] { [] }
    func transcript(_ output: TaskOutput) async throws -> [HistoryEntry] { [] }
    func catalog(in folder: URL) async throws -> EngineCatalog { .empty }
}

/// The search over a window whose own view takes every key it gets.
@MainActor
@Suite(.serialized) struct SearchWindowTests {
    fileprivate final class KeyCounter: NSView {
        var keys = 0
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { keys += 1 }
    }

    @MainActor fileprivate final class Shown {
        let storage = FileManager.default.temporaryDirectory.appending(path: "SearchWindowTests-\(UUID().uuidString)")
        let workspace: Workspace
        let search: SessionSearch
        let window: NSWindow
        let behind = KeyCounter(frame: NSRect(x: 0, y: 0, width: 100, height: 100))

        init(_ texts: [String: String] = ["a": "The approval card", "b": "Another card", "c": "Nothing"]) async {
            try? FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            workspace = Workspace(engines: [SavedSessions(texts: texts)], storage: storage)
            _ = workspace.addProject(URL(fileURLWithPath: "/tmp/search-window", isDirectory: true))
            await workspace.refresh()
            search = SessionSearch(workspace: workspace, file: storage.appending(path: "search.sqlite"))
            window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 900, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: Color.clear.searchWindow(search))
            host.addSubview(behind)
            window.contentView = host
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(behind)
        }

        func open() async throws {
            search.opened()
            for _ in 0..<2_000 where panel == nil { try? await Task.sleep(for: .milliseconds(1)) }
            #expect(field?.currentEditor() != nil, "what is typed as soon as it shows would be lost")
            await until { !self.search.results.isEmpty && self.search.progress == nil }
        }

        func close() {
            search.closed()
            window.orderOut(nil)
            window.contentView = nil
            try? FileManager.default.removeItem(at: storage)
        }

        var panel: NSWindow? { window.childWindows?.first { Self.field(in: $0.contentView!) != nil } }

        var field: NSTextField? { panel?.contentView.flatMap(Self.field) }

        private static func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }

        func until(_ isTrue: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
            for _ in 0..<200 where !isTrue() { try? await Task.sleep(for: .milliseconds(10)) }
            #expect(isTrue(), sourceLocation: sourceLocation)
        }

        /// `finding`: how many sessions are found once they have been read, which may still be going on.
        func type(_ text: String, finding count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
            field?.currentEditor()?.insertText(text)
            await until({
                self.search.answeredQuery == self.field?.stringValue && self.search.results.count == count
                    && self.search.progress == nil
            }, sourceLocation: sourceLocation)
        }

        /// Straight to the panel: the app sends keys to whichever window is key, which may be another test's.
        func key(_ characters: String, code: UInt16) {
            if let event = event(characters, code: code) { panel?.sendEvent(event) }
        }

        func event(_ characters: String, code: UInt16) -> NSEvent? {
            guard let panel else { return nil }
            return NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
        }

        func down() { key("\u{F701}", code: 125) }
        func enter() { key("\r", code: 36) }
        func escape() { key("\u{1B}", code: 53) }
    }

    @Test(arguments: [nil, NSAppearance.Name.aqua])
    func itTakesItsWindowsOwnAppearance(_ name: NSAppearance.Name?) async throws {
        let shown = await Shown()
        defer { shown.close() }
        shown.window.appearance = name.flatMap(NSAppearance.init(named:))
        try await shown.open()
        #expect(shown.panel?.appearance?.name == name)
    }

    @Test func arrowsChooseAndReturnOpensAtTheMessage() async throws {
        let shown = await Shown()
        defer { shown.close() }
        try await shown.open()
        await shown.type("card", finding: 2)
        #expect(shown.search.results.map(\.session.ref.sessionID) == ["b", "a"])
        shown.down()
        #expect(shown.search.chosen?.sessionID == "a")
        shown.enter()
        await shown.until { shown.panel == nil }
        #expect(shown.workspace.selection?.sessionID == "a")
        #expect(shown.workspace.threadTarget?.itemID == "assistant-a")
        #expect(!shown.search.isOpen)
    }

    @Test func escapeClosesAndTheFocusGoesBack() async throws {
        let shown = await Shown()
        defer { shown.close() }
        try await shown.open()
        shown.escape()
        await shown.until { shown.panel == nil }
        #expect(shown.window.firstResponder === shown.behind)
        #expect(shown.workspace.selection == nil)
    }

    @Test func noKeyReachesWhatIsBehind() async throws {
        let shown = await Shown()
        defer { shown.close() }
        try await shown.open()
        await shown.type("zzz", finding: 0)
        shown.key("1", code: 18)
        shown.enter()
        shown.key("\t", code: 48)
        shown.down()
        try await Task.sleep(for: .milliseconds(100))
        #expect(shown.panel != nil, "Return with nothing found leaves it open")
        #expect(shown.behind.keys == 0)
        await shown.until { shown.field?.stringValue == "zzz1" }
        #expect(shown.field?.stringValue == "zzz1")
    }

    @Test func askingAgainGivesItTheKeysBack() async throws {
        let shown = await Shown()
        defer { shown.close() }
        try await shown.open()
        await shown.type("card", finding: 2)
        shown.window.makeKey()
        #expect(shown.panel?.isKeyWindow == false)
        // Not `isKeyWindow` later: another test's window may have taken the keys again by then.
        var gotKeys = false
        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: shown.panel, queue: nil) { _ in
                MainActor.assumeIsolated { gotKeys = true }
            }
        defer { NotificationCenter.default.removeObserver(observer) }
        shown.search.opened()
        await shown.until { gotKeys }
    }

    @Test func theLastSearchIsThereSelected() async throws {
        let shown = await Shown()
        defer { shown.close() }
        try await shown.open()
        await shown.type("card", finding: 2)
        shown.escape()
        await shown.until { shown.panel == nil }
        try await shown.open()
        #expect(shown.field?.stringValue == "card")
        #expect(shown.field?.currentEditor()?.selectedRange == NSRange(location: 0, length: 4))
        await shown.until { shown.search.results.count == 2 }
        await shown.type("nothing", finding: 1)
        #expect(shown.field?.stringValue == "nothing")
        shown.search.opened()
        await shown.until { shown.field?.currentEditor()?.selectedRange.length == 7 }
    }

    @Test func itSaysWhatItFound() async throws {
        let shown = await Shown()
        defer { shown.close() }
        #expect(SearchText.status(shown.search).isEmpty && SearchText.nothingFound(shown.search) == nil)
        try await shown.open()
        #expect(SearchText.status(shown.search).isEmpty)
        await shown.type("card", finding: 2)
        #expect(SearchText.status(shown.search) == "2 sessions")
        await shown.type(" approval", finding: 1)
        #expect(SearchText.status(shown.search) == "1 session")
        await shown.type(" zzz", finding: 0)
        #expect(SearchText.nothingFound(shown.search) == "No session mentions “card approval zzz”")
    }

    @Test func wordsFoundAreMarked() {
        let marked = SearchResultRow.marked("The approval card", [4..<12])
        let runs = marked.runs.filter { $0.backgroundColor != nil }.map { String(marked[$0.range].characters) }
        #expect(runs == ["approval"])
        #expect(SearchResultRow.marked("Short", [3..<99]).runs.allSatisfy { $0.backgroundColor == nil })
    }
}

/// Here, since an open menu sees every key and click of the app, and these tests run one at a time.
extension ComposerMenuTests {
    @Test func anOpenMenuClosesAndTakesNoKeys() async throws {
        let shown = await SearchWindowTests.Shown()
        defer { shown.close() }
        let menu = MenuPanelController()
        var taken = 0
        var isMenuOpen = true
        menu.anchor = shown.behind
        menu.onKey = { _ in
            taken += 1
            return true
        }
        menu.onDismiss = {
            isMenuOpen = false
            menu.close()
        }
        menu.update(isPresented: true, root: AnyView(Text("Menu")))
        defer { menu.close() }
        shown.search.opened()
        await shown.until { shown.field?.currentEditor() != nil }
        #expect(!isMenuOpen)
        await shown.type("card", finding: 2)
        // Through the app, where the menu watches.
        NSApplication.shared.sendEvent(try #require(shown.event("\u{F701}", code: 125)))
        #expect(taken == 0)
    }

    @Test func aClickOutsideTheSearchCloses() async throws {
        let shown = await SearchWindowTests.Shown()
        defer { shown.close() }
        try await shown.open()
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: shown.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        NSApplication.shared.sendEvent(click)
        await shown.until { shown.panel == nil }
    }
}
