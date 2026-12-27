import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#opening-at-a-message
/// Takes the thread to one row and marks it for a moment.
@MainActor @Observable
final class ThreadJump {
    enum Step { case row(String), offset(CGFloat) }

    static let gap: CGFloat = 24
    private static let layoutTime = Duration.milliseconds(30)
    private static let markTime = Duration.seconds(2)
    private static let mostSteps = 14

    /// The row it goes to, then the one it marks. It stays after that, since a row that is no longer it is built anew.
    struct Goal: Equatable {
        let rowID: String
        var isMarked = false
    }

    private(set) var goal: Goal?
    /// Where that row starts in the thread's content; nil until it is laid out.
    @ObservationIgnored private(set) var top: CGFloat?
    @ObservationIgnored private var going: Task<Void, Never>?
    @ObservationIgnored private var fading: Task<Void, Never>?

    func goalMoved(to top: CGFloat) { self.top = top }

    /// Where to look for a row that isn't laid out, as a part of the content's height: by its number, then around that.
    static func guess(_ step: Int, index: Int, count: Int) -> CGFloat {
        let distance = CGFloat((step + 1) / 2) * 0.04 * (step.isMultiple(of: 2) ? -1 : 1)
        return min(max(CGFloat(index) / CGFloat(max(count, 1)) + distance, 0), 1)
    }

    /// `metrics` is asked again after each step, since the content's height changes as rows are laid out.
    func go(to id: String, among rows: [String], metrics: @escaping () -> ScrollMetrics?,
            scroll: @escaping (Step) -> Void, onLanding: @escaping () -> Void) {
        going?.cancel()
        fading?.cancel()
        if goal?.rowID != id { top = nil }
        goal = Goal(rowID: id)
        scroll(.row(id))
        going = Task {
            let index = rows.firstIndex(of: id) ?? 0
            for step in 0..<Self.mostSteps where top == nil {
                guard await isLaidOut() else { return }
                if top != nil { break }
                if let height = metrics()?.contentHeight {
                    scroll(.offset(Self.guess(step, index: index, count: rows.count) * height))
                }
                guard await isLaidOut() else { return }
                scroll(.row(id))
            }
            for _ in 0..<3 {
                guard await isLaidOut() else { return }
                guard let top, let metrics = metrics() else { break }
                let wanted = max(0, min(top - Self.gap, metrics.contentHeight - metrics.containerHeight))
                if abs(metrics.offset - wanted) < 1 { break }
                scroll(.offset(wanted))
            }
            guard !Task.isCancelled else { return }
            going = nil
            onLanding()
            mark()
        }
    }

    /// The reader went elsewhere; a row already reached stays marked for its time.
    func cancel() {
        guard let going else { return }
        going.cancel()
        self.going = nil
        goal = nil
        top = nil
    }

    /// False once cancelled.
    private func isLaidOut() async -> Bool {
        try? await Task.sleep(for: Self.layoutTime)
        return !Task.isCancelled
    }

    private func mark() {
        withAnimation(Motion.move.fade()) { goal?.isMarked = true }
        fading = Task {
            try? await Task.sleep(for: Self.markTime)
            guard !Task.isCancelled else { return }
            withAnimation(Motion.move.fade()) { goal?.isMarked = false }
        }
    }
}

extension ThreadJump {
    /// The row an item is in; for a hidden item the next row of its turn, else the one before.
    static func rowID(for itemID: String, in rows: [ThreadRow], model: SessionModel) -> String? {
        var places: [String: String] = [:]
        for row in rows {
            if case .work(_, _, let items, _, _) = row {
                for item in items { places[item.id] = row.id }
            } else {
                places[row.id] = row.id
            }
        }
        if let place = places[itemID] { return place }
        guard let turn = model.turns.first(where: { $0.itemIDs.contains(itemID) }) else { return nil }
        let items = model.items(of: turn).map(\.id)
        guard let index = items.firstIndex(of: itemID) else { return nil }
        return (items[index...] + items[..<index].reversed()).lazy.compactMap { places[$0] }.first
    }
}

enum FoundOutline {
    static let color = ActivityPalette.thread(2)
    static let width: CGFloat = 2
}

/// Behind the row a jump goes to: says where that row starts in the thread's content, and marks it.
struct FoundRow: View {
    let isMarked: Bool
    let onMove: (_ top: CGFloat) -> Void

    private static let gap: CGFloat = 8

    var body: some View {
        Corner.shape(Corner.block)
            .strokeBorder(FoundOutline.color, lineWidth: FoundOutline.width)
            .padding(-Self.gap)
            .opacity(isMarked ? 1 : 0)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .thread).minY } action: { onMove($0) }
            .accessibilityHidden(true)
    }
}
