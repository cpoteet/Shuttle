import Foundation
import ShuttleCore

// See docs/notes/implementation-notes.md#session-lists
nonisolated struct SidebarSessions: Equatable {
    static let short = 3, step = 5

    let rows: [SidebarSession]
    /// The limit "Show more" sets; nil leaves that row out.
    let moreLimit: Int?
    /// The limit "Show fewer" sets; nil leaves that row out.
    let fewerLimit: Int?

    init(_ sessions: [SidebarSession], limit: Int, isSearching: Bool = false, keeps: (SessionRef) -> Bool) {
        rows = isSearching ? sessions
            : sessions.enumerated().filter { $0.offset < limit || keeps($0.element.ref) }.map(\.element)
        moreLimit = rows.count < sessions.count ? limit + Self.step : nil
        fewerLimit = !isSearching && limit > Self.short && sessions.count > Self.short ? Self.short : nil
    }

    /// Where a new session starts when nobody said where.
    static func newSessionSection(selected: UUID?, lastAdded: UUID?, projects: [UUID]) -> UUID {
        if let selected, selected == Project.noFolderID || projects.contains(selected) { return selected }
        if let lastAdded, projects.contains(lastAdded) { return lastAdded }
        return projects.count == 1 ? projects[0] : Project.noFolderID
    }
}
