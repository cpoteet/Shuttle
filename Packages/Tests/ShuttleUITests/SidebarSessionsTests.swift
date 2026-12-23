import AppKit
import Foundation
import ShuttleCore
import SwiftUI
import Synchronization
import Testing
@testable import ShuttleUI

struct SidebarSessionsTests {
    private static let project = UUID()

    /// "1" is the newest.
    private static func sessions(_ count: Int) -> [SidebarSession] {
        (0..<count).map { index in
            let ref = SessionRef(engine: EngineID(rawValue: "one"), sessionID: "\(index + 1)", projectID: project)
            return SidebarSession(ref: ref, title: "\(index + 1)",
                                  updatedAt: Date(timeIntervalSince1970: Double(1000 - index)))
        }
    }

    private func ids(_ rows: [SidebarSession]) -> [String] { rows.map(\.ref.sessionID) }

    private func list(_ count: Int, limit: Int, isSearching: Bool = false, keeping kept: String? = nil)
        -> SidebarSessions {
        SidebarSessions(Self.sessions(count), limit: limit, isSearching: isSearching) { $0.sessionID == kept }
    }

    @Test func showMoreAddsFiveWhileSomethingIsHidden() {
        let three = list(10, limit: SidebarSessions.short)
        #expect(ids(three.rows) == ["1", "2", "3"])
        #expect(three.moreLimit == 8)

        let eight = list(10, limit: 8)
        #expect(ids(eight.rows) == ["1", "2", "3", "4", "5", "6", "7", "8"])
        #expect(eight.moreLimit == 13)
        #expect(list(10, limit: 13).rows.count == 10)
        #expect(list(10, limit: 13).moreLimit == nil)
    }

    @Test func showFewerGoesBackToThreeOnceMoreWereShown() {
        #expect(list(10, limit: 3).fewerLimit == nil)
        #expect(list(10, limit: 8).fewerLimit == 3)
        #expect(list(10, limit: 13).fewerLimit == 3)
        #expect(list(4, limit: 8).fewerLimit == 3)
        #expect(list(3, limit: 8).fewerLimit == nil)
    }

    @Test func aSearchShowsEveryMatchAndNeitherRow() {
        for limit in [3, 8] {
            let found = list(10, limit: limit, isSearching: true)
            #expect(found.rows == Self.sessions(10))
            #expect(found.moreLimit == nil && found.fewerLimit == nil)
        }
    }

    @Test func aKeptSessionStaysInItsDatePosition() {
        #expect(ids(list(10, limit: 3, keeping: "6").rows) == ["1", "2", "3", "6"])
        #expect(list(10, limit: 3, keeping: "6").moreLimit == 8)
        #expect(ids(list(4, limit: 3, keeping: "4").rows) == ["1", "2", "3", "4"])
        #expect(list(4, limit: 3, keeping: "4").moreLimit == nil)
    }

    @Test func aKeptSessionAmongTheFirstAddsNothing() {
        #expect(list(10, limit: 3, keeping: "2") == list(10, limit: 3))
    }

    @Test(arguments: [0, 1, 3]) func aShortListHidesNothing(count: Int) {
        #expect(list(count, limit: 3).rows == Self.sessions(count))
        #expect(list(count, limit: 3).moreLimit == nil)
    }

    @Test func aNewSessionGoesWhereTheSelectedOneIs() {
        let (one, two, removed) = (UUID(), UUID(), UUID())
        let none = Project.noFolderID
        func section(_ selected: UUID?, added: UUID? = nil, _ projects: [UUID]) -> UUID {
            SidebarSessions.newSessionSection(selected: selected, lastAdded: added, projects: projects)
        }
        #expect(section(one, added: two, [one, two]) == one)
        #expect(section(none, added: two, [one, two]) == none)
        #expect(section(none, [one]) == none)
        #expect(section(nil, added: two, [one, two]) == two)
        #expect(section(removed, added: two, [one, two]) == two)
        #expect(section(nil, added: removed, [one]) == one)
        #expect(section(nil, [one]) == one)
        #expect(section(nil, [one, two]) == none)
        #expect(section(removed, added: removed, [one, two]) == none)
        #expect(section(nil, []) == none)
    }
}

@MainActor
struct SidebarListTests {
    @Test func aSectionIsShortAndArrowKeysSkipShowMore() async throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storage) }
        let ticks = Mutex(Date(timeIntervalSince1970: 1000))
        let workspace = Workspace(engines: [], storage: storage, now: {
            ticks.withLock { date in
                date += 1
                return date
            }
        })
        defer { workspace.terminateAllNow() }
        let long = workspace.addProject(storage.appendingPathComponent("long"))
        let next = workspace.addProject(storage.appendingPathComponent("next"))
        let engine = EngineID(rawValue: "one")
        let below = workspace.newSession(in: next.id, engine: engine)
        workspace.selection = below
        let newestFirst = Array((0..<10).map { _ in workspace.newSession(in: long.id, engine: engine) }.reversed())

        let scratch = try ScratchDefaults()
        defer { scratch.remove() }
        let defaults = scratch.defaults
        let host = NSHostingView(rootView: SidebarView(workspace: workspace).defaultAppStorage(defaults)
            .frame(width: 256, height: 600))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 256, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        await until { Self.table(in: host) != nil }
        let table = try #require(Self.table(in: host))
        workspace.selection = newestFirst[1]
        // No folder: header. Long: header, three sessions, Show more. Next: header, one session.
        await until { table.numberOfRows == 8 && table.selectedRow == 3 }
        #expect(table.numberOfRows == 8)

        window.makeFirstResponder(table)
        press(.downArrow, on: table)
        await until { workspace.selection == newestFirst[2] }
        #expect(workspace.selection == newestFirst[2])
        press(.downArrow, on: table)
        await until { workspace.selection == below }
        #expect(workspace.selection == below)
        press(.upArrow, on: table)
        await until { workspace.selection == newestFirst[2] }
        #expect(workspace.selection == newestFirst[2])

        workspace.selection = newestFirst[6]
        await until { table.numberOfRows == 9 }
        #expect(table.numberOfRows == 9)

        let waiting = await workspace.controller(for: newestFirst[8])
        waiting.model.apply(.approvalRequested(ApprovalRequest(id: "r", toolCallID: nil, kind: .tool(
            name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil))))
        // Its own row, and the status area: heading, row.
        await until { table.numberOfRows == 12 }
        #expect(table.numberOfRows == 12)
        #expect(defaults.string(forKey: "sidebarExpandedProjects") != nil)
    }

    @Test func withoutAProjectToPickANewSessionHasNoFolder() async throws {
        let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storage) }
        let workspace = Workspace(engines: [], storage: storage)
        defer { workspace.terminateAllNow() }
        let one = workspace.addProject(storage.appendingPathComponent("one"))
        _ = workspace.addProject(storage.appendingPathComponent("two"))

        let scratch = try ScratchDefaults()
        defer { scratch.remove() }
        scratch.defaults.set("[\"\(Project.noFolderID)\"]", forKey: "sidebarExpandedProjects")
        let host = NSHostingView(rootView: SidebarView(workspace: workspace).defaultAppStorage(scratch.defaults)
            .frame(width: 256, height: 600))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 256, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        await until { Self.table(in: host)?.numberOfRows == 4 }
        let table = try #require(Self.table(in: host))
        // No folder: header, "No sessions yet". Then two closed projects.
        #expect(table.numberOfRows == 4)

        let inOne = workspace.newSession(in: one.id, engine: EngineID(rawValue: "one"))
        workspace.selection = inOne
        await until { table.numberOfRows == 5 && table.selectedRow == 3 }
        window.makeFirstResponder(table)
        press(.upArrow, on: table)
        try await Task.sleep(for: .milliseconds(200))
        #expect(workspace.selection == inOne)

        workspace.selection = nil
        await until { table.selectedRow == -1 }
        let newSessionRow = NSPoint(x: 60, y: host.bounds.height - 18)
        await window.click(at: newSessionRow)
        await until { workspace.selection != nil }
        let first = try #require(workspace.selection)
        #expect(workspace.isNoFolder(first))
        await window.click(at: newSessionRow)
        await until { workspace.selection != first }
        #expect(workspace.sessions[Project.noFolderID]?.count == 2)
        #expect(NSApp.modalWindow == nil)
    }

    private func until(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func press(_ key: NSEvent.SpecialKey, on view: NSView) {
        let characters = String(Character(key.unicodeScalar))
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
                                     timestamp: 0, windowNumber: view.window?.windowNumber ?? 0, context: nil,
                                     characters: characters, charactersIgnoringModifiers: characters,
                                     isARepeat: false, keyCode: key == .downArrow ? 125 : 126)
        if let event { view.keyDown(with: event) }
    }

    private static func table(in view: NSView) -> NSTableView? {
        (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
    }
}
