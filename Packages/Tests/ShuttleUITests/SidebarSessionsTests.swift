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
        // Long: header, three sessions, Show more. Next: header, one session.
        await until { table.numberOfRows == 7 && table.selectedRow == 2 }
        #expect(table.numberOfRows == 7)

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
        await until { table.numberOfRows == 8 }
        #expect(table.numberOfRows == 8)

        let waiting = await workspace.controller(for: newestFirst[8])
        waiting.model.apply(.approvalRequested(ApprovalRequest(id: "r", toolCallID: nil, kind: .tool(
            name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil))))
        await until { table.numberOfRows == 9 }
        #expect(table.numberOfRows == 9)
        #expect(defaults.string(forKey: "sidebarExpandedProjects") != nil)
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
