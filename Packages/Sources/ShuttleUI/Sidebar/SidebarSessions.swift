import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#session-lists
nonisolated struct SidebarSessions: Equatable {
    static let short = 3, step = 5, shortFamily = 5

    /// Which parents are open, and how many sub-sessions they show where that isn't `shortFamily`. By session id.
    struct Folds: Equatable {
        var open: Set<String> = []
        var limits: [String: Int] = [:]
    }

    enum Row: Equatable, Identifiable {
        case session(SidebarSession)
        /// `inside`: its sub-sessions, newest first.
        case parent(SidebarSession, isOpen: Bool, inside: [SessionRef])
        case child(SidebarSession)
        /// With the limit it sets for that parent.
        case more(SessionRef, limit: Int)
        case fewer(SessionRef, limit: Int)

        enum ID: Hashable { case session(SessionRef), more(SessionRef), fewer(SessionRef) }

        var id: ID {
            switch self {
            case .session(let session), .parent(let session, _, _), .child(let session): .session(session.ref)
            case .more(let parent, _): .more(parent)
            case .fewer(let parent, _): .fewer(parent)
            }
        }

        var session: SidebarSession? {
            switch self {
            case .session(let session), .parent(let session, _, _), .child(let session): session
            case .more, .fewer: nil
            }
        }
    }

    private struct Family {
        let top: SidebarSession
        var children: [SidebarSession] = []
    }

    let lines: [Row]
    /// The limit "Show more" sets; nil leaves that row out.
    let moreLimit: Int?
    /// The limit "Show fewer" sets; nil leaves that row out.
    let fewerLimit: Int?

    /// `sessions` are newest first. `isFlat` shows sub-sessions like any session.
    init(_ sessions: [SidebarSession], limit: Int, isSearching: Bool = false, isFlat: Bool = false,
         folds: Folds = Folds(), keeps: (SessionRef) -> Bool) {
        let families = isSearching || isFlat ? sessions.map { Family(top: $0) } : Self.families(sessions)
        let shown = isSearching ? families : families.enumerated().filter { index, family in
            index < limit || keeps(family.top.ref) || family.children.contains { keeps($0.ref) }
        }.map(\.element)
        lines = shown.flatMap { Self.lines(of: $0, folds: folds, keeps: keeps) }
        moreLimit = shown.count < families.count ? limit + Self.step : nil
        fewerLimit = !isSearching && limit > Self.short && families.count > Self.short ? Self.short : nil
    }

    var rows: [SidebarSession] { lines.compactMap(\.session) }

    /// Under the section's heading, with "No sessions yet", "Show more" and "Show fewer".
    var rowCount: Int { max(lines.count, 1) + (moreLimit == nil ? 0 : 1) + (fewerLimit == nil ? 0 : 1) }

    /// In the order of the newest session in each.
    private static func families(_ sessions: [SidebarSession]) -> [Family] {
        let parents = Set(sessions.compactMap(\.parent))
        guard !parents.isEmpty else { return sessions.map { Family(top: $0) } }
        var tops: [SessionRef: SidebarSession] = [:]
        for session in sessions where session.parent == nil && parents.contains(session.ref) {
            tops[session.ref] = session
        }
        var families: [Family] = []
        var places: [SessionRef: Int] = [:]
        for session in sessions {
            let parent = session.parent.flatMap { tops[$0] }
            let top = parent ?? session
            let place = places[top.ref] ?? families.count
            if place == families.count {
                places[top.ref] = place
                families.append(Family(top: top))
            }
            if parent != nil { families[place].children.append(session) }
        }
        return families
    }

    private static func lines(of family: Family, folds: Folds, keeps: (SessionRef) -> Bool) -> [Row] {
        let top = family.top, children = family.children
        guard !children.isEmpty else { return [.session(top)] }
        let isOpen = folds.open.contains(top.ref.sessionID)
        let parent = Row.parent(top, isOpen: isOpen, inside: children.map(\.ref))
        guard isOpen else { return [parent] }
        let limit = folds.limits[top.ref.sessionID] ?? shortFamily
        let shown = children.enumerated().filter { $0.offset < limit || keeps($0.element.ref) }.map(\.element)
        var lines = [parent] + shown.map(Row.child)
        if shown.count < children.count { lines.append(.more(top.ref, limit: limit + step)) }
        if limit > shortFamily && children.count > shortFamily { lines.append(.fewer(top.ref, limit: shortFamily)) }
        return lines
    }

    /// Where a new session starts when nobody said where.
    static func newSessionSection(selected: UUID?, lastAdded: UUID?, projects: [UUID]) -> UUID {
        if let selected, selected == Project.noFolderID || projects.contains(selected) { return selected }
        if let lastAdded, projects.contains(lastAdded) { return lastAdded }
        return projects.count == 1 ? projects[0] : Project.noFolderID
    }
}
