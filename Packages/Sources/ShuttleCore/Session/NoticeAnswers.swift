import Foundation
import Observation

// See docs/notes/implementation-notes.md#answers-from-a-notification
@MainActor
public final class NoticeAnswers {
    private struct Entry {
        let ref: SessionRef
        let request: ApprovalRequest
        /// Which process asked, since request ids can start over in the next one.
        let open: Int?
    }

    private let workspace: Workspace
    private let onGone: ([String]) -> Void
    private var entries: [String: Entry] = [:]
    private var watchCount = 0

    /// `onGone`: ids whose request no longer waits, or not as it was shown.
    public init(workspace: Workspace, onGone: @escaping ([String]) -> Void) {
        self.workspace = workspace
        self.onGone = onGone
    }

    public var openIDs: [String] { Array(entries.keys) }

    public func track(_ id: String, _ request: ApprovalRequest, of ref: SessionRef) {
        entries[id] = Entry(ref: ref, request: request, open: workspace.hostedController(for: ref)?.openCount)
        watch()
    }

    public func isOpen(_ id: String) -> Bool {
        entries[id].map(isPending) ?? false
    }

    public func answer(_ id: String, with decision: ApprovalDecision) async {
        guard let entry = entries.removeValue(forKey: id), isPending(entry) else { return }
        await workspace.hostedController(for: entry.ref)?.respond(to: entry.request.id, with: decision)
    }

    private func isPending(_ entry: Entry) -> Bool {
        guard let controller = workspace.hostedController(for: entry.ref) else { return false }
        return controller.model.pendingApprovals.contains(entry.request) && controller.openCount == entry.open
    }

    private func watch() {
        watchCount += 1
        let count = watchCount
        let gone = withObservationTracking {
            entries.filter { !isPending($0.value) }.map(\.key)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.watchCount == count else { return }
                self.watch()
            }
        }
        guard !gone.isEmpty else { return }
        for id in gone { entries[id] = nil }
        onGone(gone)
    }
}
