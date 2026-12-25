import AppKit
import ShuttleCore
import SwiftUI
import Synchronization
import Testing
@testable import ShuttleUI

struct StatusLookTests {
    @Test func everyStatusHasItsWords() {
        let expected: [(SessionStatus, reason: String, word: String)] = [
            (.approval, "Needs approval", "Approve"), (.question, "Has a question", "Question"),
            (.failed, "Stopped with an error", "Error"), (.working, "Working", "Working"),
            (.finished, "Finished", "Finished"),
        ]
        for (status, reason, word) in expected {
            #expect(StatusLook(status)?.reason == reason)
            #expect(StatusLook(status)?.word == word)
        }
        #expect(StatusLook(.idle) == nil)
    }

    @Test func onlyWhatNeedsTheUserHasAColoredWord() {
        for status in [SessionStatus.approval, .question, .failed] {
            #expect(StatusLook(status)?.wordColor == StatusLook(status)?.color)
        }
        for status in [SessionStatus.working, .finished] {
            #expect(StatusLook(status)?.wordColor == ActivityPalette.secondary)
        }
        #expect(StatusLook(.finished)?.color == ActivityPalette.finished)
    }

    @Test func folderCount() {
        #expect(StatusLook.folderCount(0) == nil)
        #expect(StatusLook.folderCount(1) == "1 needs you")
        #expect(StatusLook.folderCount(2) == "2 need you")
    }
}

@MainActor
@Suite(.serialized)
struct StatusAreaTests {
    /// One project with `count` sessions, newest first, and the sidebar in a window.
    @MainActor private final class Sidebar {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        let workspace: Workspace
        let sessions: [SessionRef]
        let scratch: ScratchDefaults
        let host: NSView
        let window: NSWindow

        init(sessions count: Int) throws {
            let ticks = Mutex(Date(timeIntervalSince1970: 1000))
            workspace = Workspace(engines: [], storage: storage, now: {
                ticks.withLock { date in
                    date += 1
                    return date
                }
            })
            let project = workspace.addProject(storage.appendingPathComponent("one"))
            let workspace = workspace
            sessions = (0..<count).map { _ in
                workspace.newSession(in: project.id, engine: EngineID(rawValue: "one"))
            }.reversed()
            workspace.selection = sessions.first
            scratch = try ScratchDefaults()
            host = NSHostingView(rootView: SidebarView(workspace: workspace).defaultAppStorage(scratch.defaults)
                .frame(width: 256, height: 700))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 256, height: 700), styleMask: [.titled],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
        }

        func ask(_ ref: SessionRef) async {
            await workspace.controller(for: ref).model.apply(.approvalRequested(ApprovalRequest(
                id: "r", toolCallID: nil,
                kind: .tool(name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil))))
        }

        var table: NSTableView? { Self.table(in: host) }
        var rows: Int { table?.numberOfRows ?? 0 }

        private static func table(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
        }

        /// Outside the list, whose cells VoiceOver's tree doesn't give here.
        func showAreaAlone(finishedLimit: Int = 3, onFinishedLimit: @escaping (Int) -> Void = { _ in }) -> NSView {
            let host = NSHostingView(rootView: VStack {
                StatusArea(workspace: workspace, notices: InAppNotices(), finishedLimit: finishedLimit,
                           onFinishedLimit: onFinishedLimit, menu: { _ in EmptyView() })
            }.frame(width: 256, height: 600))
            window.contentView = host
            return host
        }

        /// Once the rows have slid into place.
        func click(row index: Int) async throws {
            try await Task.sleep(for: .milliseconds(400))
            let table = try #require(table)
            let row = table.rect(ofRow: index)
            await window.click(at: table.convert(NSPoint(x: row.midX, y: row.midY), to: nil))
        }

        func close() {
            window.orderOut(nil)
            scratch.remove()
            workspace.terminateAllNow()
            try? FileManager.default.removeItem(at: storage)
        }
    }

    private func until(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    // No folder: header. One: header and its two sessions.
    private static let quiet = 4

    @Test func theAreaComesAndGoesWithWhatIsHappening() async throws {
        let sidebar = try Sidebar(sessions: 2)
        defer { sidebar.close() }
        await until { sidebar.rows == Self.quiet }
        #expect(sidebar.rows == Self.quiet)

        // Heading, one row.
        await sidebar.ask(sidebar.sessions[1])
        await until { sidebar.rows == Self.quiet + 2 }
        #expect(sidebar.rows == Self.quiet + 2)

        let model = await sidebar.workspace.controller(for: sidebar.sessions[1]).model
        model.apply(.approvalWithdrawn(id: "r"))
        await until { sidebar.rows == Self.quiet }
        #expect(sidebar.rows == Self.quiet)
    }

    @Test func clickingAFolderClosesAndOpensIt() async throws {
        let sidebar = try Sidebar(sessions: 2)
        defer { sidebar.close() }
        await until { sidebar.rows == Self.quiet }
        for rows in [Self.quiet - 2, Self.quiet] {
            try await sidebar.click(row: 1)
            await until { sidebar.rows == rows }
            #expect(sidebar.rows == rows)
        }
    }

    /// The same session in both lists must not share a row's identity: the list then draws one as the other.
    @Test func folderRowsStayFolderRows() async throws {
        let sidebar = try Sidebar(sessions: 2)
        defer { sidebar.close() }
        await sidebar.ask(sidebar.sessions[1])
        await until { sidebar.rows == Self.quiet + 2 }
        try await Task.sleep(for: .milliseconds(400))
        let table = try #require(sidebar.table)
        let heights = (0..<sidebar.rows).map { table.rect(ofRow: $0).height }
        let status = heights[1], folder = heights.suffix(2)
        #expect(folder.allSatisfy { $0 == SidebarMetrics.folderRow }, "\(heights)")
        #expect(status > SidebarMetrics.folderRow, "\(heights)")
    }

    @Test func arrowKeysPassOverTheStatusArea() async throws {
        let sidebar = try Sidebar(sessions: 2)
        defer { sidebar.close() }
        await sidebar.ask(sidebar.sessions[1])
        await until { sidebar.rows == Self.quiet + 2 && sidebar.table?.selectedRow ?? -1 >= 0 }
        let table = try #require(sidebar.table)
        sidebar.window.makeFirstResponder(table)
        for _ in 0..<4 {
            let key = NSEvent.SpecialKey.upArrow
            let characters = String(Character(key.unicodeScalar))
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                windowNumber: sidebar.window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 126))
            table.keyDown(with: event)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(table.selectedRow >= 2 + 2)
        #expect(sidebar.sessions.contains { $0 == sidebar.workspace.selection })
    }

    @Test func clickingFinishedSessionsOpensOneAfterAnother() async throws {
        let sidebar = try Sidebar(sessions: 3)
        defer { sidebar.close() }
        for ref in sidebar.sessions.dropFirst() { sidebar.workspace.markUnread(ref) }
        for left in [1, 0] {
            await until { sidebar.workspace.statusGroups.finished.count == left + 1 }
            let first = try #require(sidebar.workspace.statusGroups.finished.first)
            try await sidebar.click(row: 1)
            await until { sidebar.workspace.selection == first.session.ref }
            #expect(sidebar.workspace.selection == first.session.ref)
            #expect(sidebar.workspace.statusGroups.finished.count == left)
        }
    }

    @Test func finishedShowsThreeThenMore() async throws {
        let sidebar = try Sidebar(sessions: 6)
        defer { sidebar.close() }
        // Both headers, three sessions, Show more.
        let quiet = 6
        await until { sidebar.rows == quiet }
        for ref in sidebar.sessions.dropFirst() { sidebar.workspace.markUnread(ref) }
        await until { sidebar.rows == quiet + 5 }
        #expect(sidebar.rows == quiet + 5)

        var asked: [Int] = []
        let host = sidebar.showAreaAlone(onFinishedLimit: { asked.append($0) })
        #expect(try await AccessibilityText.press("Show more", in: host))
        #expect(asked == [8])
        let texts = try await AccessibilityText.read(in: sidebar.showAreaAlone(finishedLimit: 8)) {
            $0.contains("Show fewer")
        }
        #expect(texts.filter { $0.contains("Finished · one") }.count == 5)
        #expect(!texts.contains("Show more"))
    }

    @Test func theAreaSaysWhyAndWhereAndClears() async throws {
        let sidebar = try Sidebar(sessions: 3)
        defer { sidebar.close() }
        await sidebar.ask(sidebar.sessions[1])
        sidebar.workspace.markUnread(sidebar.sessions[2])
        let host = sidebar.showAreaAlone()
        let texts = try await AccessibilityText.read(in: host) { $0.contains { $0.contains("Finished · one") } }
        for expected in ["Needs you", "Needs approval · one", "Finished · one"] {
            #expect(texts.contains { $0.contains(expected) }, "\(expected) in \(texts)")
        }
        #expect(!texts.contains { $0.contains("Working") })
        #expect(try await AccessibilityText.press("Clear", in: host))
        await until { sidebar.workspace.statusGroups.finished.isEmpty }
        #expect(sidebar.workspace.statusGroups.finished.isEmpty)
        #expect(sidebar.workspace.statusGroups.needsYou.count == 1)
    }

    /// The secondary text color is too faint on the open session's gold.
    @Test func theOpenSessionsRowHasNoSecondaryText() async throws {
        for isOpen in [false, true] {
            let sidebar = try Sidebar(sessions: 2)
            defer { sidebar.close() }
            sidebar.window.appearance = NSAppearance(named: .darkAqua)
            sidebar.window.colorSpace = .sRGB
            await sidebar.ask(sidebar.sessions[isOpen ? 0 : 1])
            let host = sidebar.showAreaAlone()
            let texts = try await AccessibilityText.frames(in: host) { $0.contains { $0.contains("Needs approval") } }
            let row = try #require(texts.first { $0.text.contains("Needs approval") }?.frame)
            let place = host.convert(sidebar.window.convertFromScreen(row), from: nil)
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: place))
            host.cacheDisplay(in: place, to: bitmap)
            var secondary = 0
            for x in 0..<bitmap.pixelsWide {
                for y in 0..<bitmap.pixelsHigh {
                    var pixel = [0, 0, 0, 0]
                    bitmap.getPixel(&pixel, atX: x, y: y)
                    if zip(pixel, [0xB0, 0xAB, 0x9F]).allSatisfy({ abs($0 - $1) <= 3 }) { secondary += 1 }
                }
            }
            #expect((secondary == 0) == isOpen, "open: \(isOpen), \(secondary) pixels")
        }
    }

    @Test func searchingHidesTheArea() async throws {
        let sidebar = try Sidebar(sessions: 2)
        defer { sidebar.close() }
        await sidebar.ask(sidebar.sessions[1])
        await until { sidebar.rows == Self.quiet + 2 }
        let field = try #require(Self.field(in: sidebar.host))
        sidebar.window.makeFirstResponder(field)
        field.currentEditor()?.insertText("New")
        // Only the project with matches: header and two sessions.
        await until { sidebar.rows == 3 }
        #expect(sidebar.rows == 3)
    }

    private static func field(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { field(in: $0) }.first
    }
}
