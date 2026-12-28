import Foundation
import Observation
import ShuttleCore

public enum PanelDetail: Equatable {
    case task(TaskItem)
    case file(FileChange, folder: URL)
    case sideChat
    case command(CommandRun)
}

// See docs/notes/implementation-notes.md#detail-panel
@MainActor @Observable
public final class PanelDetails {
    struct Entry: Identifiable {
        let id: Int
        let detail: PanelDetail
    }

    private(set) var entries: [Entry] = []
    @ObservationIgnored private var lastID = 0

    public init() {}

    public var stack: [PanelDetail] { entries.map(\.detail) }
    public var current: PanelDetail? { entries.last?.detail }

    /// From the thread or Activity: replaces everything.
    public func show(_ detail: PanelDetail) {
        entries = [entry(detail)]
    }

    /// From inside a detail.
    public func push(_ detail: PanelDetail) {
        entries.append(entry(detail))
    }

    public func back() {
        _ = entries.popLast()
    }

    public func closeAll() {
        entries = []
    }

    public func toggleSideChat() {
        if current == .sideChat { closeAll() } else { show(.sideChat) }
    }

    /// The toolbar button: returns whether Activity shows afterwards.
    public func toggleActivity(isShown: Bool) -> Bool {
        guard current != nil else { return !isShown }
        closeAll()
        return true
    }

    /// The panel's X: returns whether Activity is on afterwards.
    public func close(isActivityOn: Bool) -> Bool {
        guard current != nil else { return false }
        closeAll()
        return isActivityOn
    }

    private func entry(_ detail: PanelDetail) -> Entry {
        lastID += 1
        return Entry(id: lastID, detail: detail)
    }
}
