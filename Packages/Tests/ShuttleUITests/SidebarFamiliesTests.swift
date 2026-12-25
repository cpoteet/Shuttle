import AppKit
import SwiftUI
import Synchronization
import Testing
@testable import ShuttleCore
@testable import ShuttleUI

struct SidebarFamiliesTests {
    private static let project = UUID()

    private static func ref(_ id: String) -> SessionRef {
        SessionRef(engine: EngineID(rawValue: "one"), sessionID: id, projectID: project)
    }

    /// Newest first; "c<p" is a session c under p.
    private static func sessions(_ names: [String]) -> [SidebarSession] {
        names.enumerated().map { index, name in
            let parts = name.split(separator: "<").map(String.init)
            return SidebarSession(ref: ref(parts[0]), title: parts[0],
                                  updatedAt: Date(timeIntervalSince1970: Double(1000 - index)),
                                  parent: parts.count > 1 ? ref(parts[1]) : nil)
        }
    }

    private static func children(_ count: Int, of parent: String) -> [String] {
        (1...count).map { "\(parent)\($0)<\(parent)" }
    }

    private func list(_ names: [String], limit: Int = 3, isSearching: Bool = false, isFlat: Bool = false,
                      open: Set<String> = [], limits: [String: Int] = [:], keeping kept: Set<String> = [])
        -> SidebarSessions {
        SidebarSessions(Self.sessions(names), limit: limit, isSearching: isSearching, isFlat: isFlat,
                        folds: SidebarSessions.Folds(open: open, limits: limits)) { kept.contains($0.sessionID) }
    }

    /// "+" is a closed parent, "-" an open one, and two spaces stand before what is under it.
    private func drawn(_ list: SidebarSessions) -> [String] {
        list.lines.map { row in
            switch row {
            case .session(let session): session.title
            case .parent(let session, let isOpen, _): (isOpen ? "-" : "+") + session.title
            case .child(let session): "  \(session.title)"
            case .more(_, let limit): "  more \(limit)"
            case .fewer(_, let limit): "  fewer \(limit)"
            }
        }
    }

    @Test func aFamilyIsClosedUntilOpened() {
        let names = ["a", "p", "p1<p", "p2<p", "b"]
        #expect(drawn(list(names)) == ["a", "+p", "b"])
        #expect(drawn(list(names, open: ["p"])) == ["a", "-p", "  p1", "  p2", "b"])
        #expect(list(names).lines[1] == .parent(Self.sessions(names)[1], isOpen: false,
                                                inside: [Self.ref("p1"), Self.ref("p2")]))
    }

    @Test func aFamilyStandsWhereItsNewestSessionIs() {
        #expect(drawn(list(["p1<p", "a", "b", "p", "c"], open: ["p"])) == ["-p", "  p1", "a", "b"])
    }

    @Test func onlyParentsAndOrdinarySessionsCount() {
        let names = ["p"] + Self.children(4, of: "p") + ["a", "b", "c"]
        let shown = list(names, open: ["p"])
        #expect(drawn(shown) == ["-p", "  p1", "  p2", "  p3", "  p4", "a", "b"])
        #expect(shown.moreLimit == 8 && shown.fewerLimit == nil)
        #expect(shown.rowCount == 8)
        #expect(list(["p"] + Self.children(4, of: "p") + ["a", "b"]).moreLimit == nil)
    }

    @Test func anOpenParentShowsFiveThenMore() {
        let names = ["p"] + Self.children(12, of: "p")
        let first = ["-p"] + (1...5).map { "  p\($0)" }
        #expect(drawn(list(names, open: ["p"])) == first + ["  more 10"])
        #expect(list(names, open: ["p"]).rowCount == 7)
        let ten = ["-p"] + (1...10).map { "  p\($0)" }
        #expect(drawn(list(names, open: ["p"], limits: ["p": 10])) == ten + ["  more 15", "  fewer 5"])
        #expect(drawn(list(names, open: ["p"], limits: ["p": 15])).suffix(2) == ["  p12", "  fewer 5"])
        #expect(drawn(list(["p"] + Self.children(5, of: "p"), open: ["p"])) == first)
    }

    @Test func aKeptSubSessionShowsPastTheLimit() {
        let names = ["p"] + Self.children(9, of: "p")
        #expect(drawn(list(names, open: ["p"], keeping: ["p8"]))
            == ["-p"] + (1...5).map { "  p\($0)" } + ["  p8", "  more 10"])
    }

    /// Otherwise what waits in it would show nowhere among the folders.
    @Test func aFamilyWithAKeptSubSessionShowsPastTheLimit() {
        let names = ["a", "b", "c", "d", "p", "p1<p", "q", "q1<q"]
        #expect(drawn(list(names, keeping: ["p1"])) == ["a", "b", "c", "+p"])
        #expect(list(names, keeping: ["p1"]).moreLimit == 8)
    }

    @Test func aSearchAndTheStatusAreaAreFlat() {
        let names = ["p1<p", "a", "p", "p2<p", "b"]
        #expect(drawn(list(names, isSearching: true, open: ["p"])) == ["p1", "a", "p", "p2", "b"])
        #expect(drawn(list(names, isFlat: true, open: ["p"])) == ["p1", "a", "p"])
    }

    @Test(arguments: [["a<gone", "b"], ["a<b", "b<a"], ["a<a", "b"], ["a<b", "b<c", "c"], ["b<c", "a<b", "c<gone"]])
    func everySessionShowsOnceWhateverTheLinks(names: [String]) {
        let all = names.map { String($0.prefix(1)) }.sorted()
        let shown = list(names, limit: 10, open: ["a", "b", "c", "gone"])
        #expect(shown.rows.map(\.title).sorted() == all)
        #expect(Set(shown.lines.map(\.id)).count == shown.lines.count)
    }
}

extension StatusAreaTests {
    /// One project's sidebar in a window: a session of its own, and a parent with sub-sessions.
    @MainActor
    struct SidebarFoldTests {
        @MainActor private final class Sidebar {
            let storage = FileManager.default.temporaryDirectory.appendingPathComponent("shuttle-\(UUID().uuidString)")
            let workspace: Workspace
            let project: Project
            let parent: SessionRef
            /// Newest first.
            let children: [SessionRef]
            let alone: SessionRef
            let scratch: ScratchDefaults
            let window: NSWindow

            init(children count: Int = 2) throws {
                let ticks = Mutex(Date(timeIntervalSince1970: 1000))
                let workspace = Workspace(engines: [], storage: storage, now: {
                    ticks.withLock { date in
                        date += 1
                        return date
                    }
                })
                self.workspace = workspace
                let project = workspace.addProject(storage.appendingPathComponent("one"))
                self.project = project
                func start() -> SessionRef { workspace.newSession(in: project.id, engine: EngineID(rawValue: "one")) }
                let parent = start()
                self.parent = parent
                children = (0..<count).map { _ in start() }.reversed()
                alone = start()
                workspace.selection = alone
                workspace.links = Dictionary(uniqueKeysWithValues: children.map {
                    ($0.sessionID, SessionLink(parentID: parent.sessionID))
                })
                scratch = try ScratchDefaults()
                window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 256, height: 700), styleMask: [.titled],
                                  backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = NSHostingView(rootView: SidebarView(workspace: workspace)
                    .defaultAppStorage(scratch.defaults).frame(width: 256, height: 700))
                window.orderFront(nil)
            }

            var table: NSTableView? { window.contentView.flatMap(Self.table) }
            var rows: Int { table?.numberOfRows ?? 0 }

            private static func table(in view: NSView) -> NSTableView? {
                (view as? NSTableView) ?? view.subviews.lazy.compactMap { table(in: $0) }.first
            }

            /// As the chevron does. Tests can't click it: see docs/notes/implementation-notes.md#session-lists
            func open(_ parents: [SessionRef]) {
                let ids = parents.map { "\"\($0.sessionID)\"" }.joined(separator: ",")
                scratch.defaults.set("[\(ids)]", forKey: "sidebarOpenParents")
            }

            func press(_ key: NSEvent.SpecialKey) throws {
                let table = try #require(table)
                window.makeFirstResponder(table)
                let characters = String(Character(key.unicodeScalar))
                let event = try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key == .downArrow ? 125 : 126))
                table.keyDown(with: event)
            }

            func ask(_ ref: SessionRef) async {
                await workspace.controller(for: ref).model.apply(.approvalRequested(ApprovalRequest(
                    id: "r", toolCallID: nil,
                    kind: .tool(name: "Run", summary: "ls", detail: nil, sessionRule: nil, switchMode: nil))))
            }

            func close() {
                window.orderOut(nil)
                scratch.remove()
                workspace.terminateAllNow()
                try? FileManager.default.removeItem(at: storage)
            }
        }

        // No folder: header. One: header, the session of its own, the parent.
        private static let closed = 4
        private static let parentRow = 3

        private func until(_ condition: () -> Bool) async {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition() && ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        }

        @Test func theRowSelectsAndLeavesTheFoldAlone() async throws {
            let sidebar = try Sidebar()
            defer { sidebar.close() }
            await until { sidebar.rows == Self.closed }
            #expect(sidebar.rows == Self.closed)
            sidebar.open([sidebar.parent])
            await until { sidebar.rows == Self.closed + 2 }
            #expect(sidebar.rows == Self.closed + 2)

            for expected in [sidebar.parent] + sidebar.children {
                try sidebar.press(.downArrow)
                await until { sidebar.workspace.selection == expected }
                #expect(sidebar.workspace.selection == expected)
            }
            #expect(sidebar.rows == Self.closed + 2)

            sidebar.open([])
            await until { sidebar.rows == Self.closed }
            #expect(sidebar.rows == Self.closed)
            #expect(sidebar.workspace.selection == sidebar.children.last)
        }

        @Test func anOpenFamilysRowsAreLikeTheOthers() async throws {
            let sidebar = try Sidebar(children: 7)
            defer { sidebar.close() }
            sidebar.open([sidebar.parent])
            // Five sub-sessions and Show more.
            await until { sidebar.rows == Self.closed + 6 }
            try await Task.sleep(for: .milliseconds(400))
            let table = try #require(sidebar.table)
            let heights = (2..<sidebar.rows).map { table.rect(ofRow: $0).height }
            #expect(heights == Array(repeating: SidebarMetrics.folderRow, count: 8))

            sidebar.workspace.selection = sidebar.children[4]
            await until { table.selectedRow == Self.closed + 4 }
            #expect(table.selectedRow == Self.closed + 4)
            // "Show more" can't be selected.
            try sidebar.press(.downArrow)
            try await Task.sleep(for: .milliseconds(200))
            #expect(sidebar.workspace.selection == sidebar.children[4])
        }

        @Test func selectingAHiddenSubSessionOpensItsParent() async throws {
            let sidebar = try Sidebar()
            defer { sidebar.close() }
            await until { sidebar.rows == Self.closed }
            sidebar.workspace.selection = sidebar.children[1]
            await until { sidebar.table?.selectedRow == Self.parentRow + 2 }
            #expect(sidebar.table?.selectedRow == Self.parentRow + 2)

            // Closed again, and opened from the status area while it is selected already.
            sidebar.open([])
            await until { sidebar.rows == Self.closed }
            #expect(sidebar.rows == Self.closed)
            sidebar.workspace.open(sidebar.children[1])
            await until { sidebar.rows == Self.closed + 2 }
            #expect(sidebar.rows == Self.closed + 2)
        }

        @Test func aParentOpensWhenItStartsASubSession() async throws {
            let sidebar = try Sidebar()
            defer { sidebar.close() }
            await until { sidebar.rows == Self.closed }
            let new = sidebar.workspace.newSession(in: sidebar.project.id, engine: EngineID(rawValue: "one"))
            sidebar.workspace.links[new.sessionID] = SessionLink(parentID: sidebar.parent.sessionID)
            await until { sidebar.rows == Self.closed + 3 }
            #expect(sidebar.rows == Self.closed + 3)
            #expect(sidebar.workspace.selection == sidebar.alone)
        }

        @Test func aClosedParentShowsWhatWaitsInside() async throws {
            let sidebar = try Sidebar()
            defer { sidebar.close() }
            await sidebar.ask(sidebar.children[1])
            // Beyond the first three, where only what is active stays.
            for _ in 0..<4 {
                _ = sidebar.workspace.newSession(in: sidebar.project.id, engine: EngineID(rawValue: "one"))
            }
            let list = SidebarSessions(sidebar.workspace.sessions[sidebar.project.id] ?? [], limit: 3) {
                sidebar.workspace.isActive($0)
            }
            guard case .parent(let session, isOpen: false, let inside) = try #require(list.lines.last) else {
                Issue.record("no closed parent in \(list.lines)")
                return
            }
            #expect(session.ref == sidebar.parent)
            #expect(sidebar.workspace.status(of: session.ref, hiding: inside) == .approval)

            let closed = try await texts(session, inside, isOpen: false, in: sidebar)
            #expect(closed.contains("Approve"))
            #expect(closed.contains("Collapsed"))
            let open = try await texts(session, inside, isOpen: true, in: sidebar)
            #expect(!open.contains("Approve"))
            #expect(open.contains("Expanded"))
        }

        /// Outside the list, whose cells VoiceOver's tree doesn't give here.
        private func texts(_ session: SidebarSession, _ inside: [SessionRef], isOpen: Bool, in sidebar: Sidebar)
            async throws -> [String] {
            var presses = 0
            let fold = SessionFold(isOpen: isOpen, inside: inside) { presses += 1 }
            let host = NSHostingView(rootView: SessionRow(session: session, workspace: sidebar.workspace, fold: fold)
                .frame(width: 256, height: 40))
            sidebar.window.contentView = host
            let label = "\(isOpen ? "Hide" : "Show") sub-sessions of \(session.title)"
            let texts = try await AccessibilityText.read(in: host) { $0.contains(label) }
            #expect(texts.contains(session.title), "\(texts)")
            #expect(try await AccessibilityText.press(label, in: host), "\(texts)")
            #expect(presses == 1)
            return texts
        }
    }
}
