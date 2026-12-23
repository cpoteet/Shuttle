import AppKit
import Observation
import ShuttleCore

/// The number of sessions that need the user, on the Dock icon, with or without a window.
@MainActor
final class DockBadge {
    private let workspace: Workspace

    init(workspace: Workspace) {
        self.workspace = workspace
    }

    func start() {
        let count = withObservationTracking {
            workspace.statusGroups.needsYou.count
        } onChange: { [weak self] in
            Task { @MainActor in self?.start() }
        }
        let label = count == 0 ? nil : String(count)
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }
}
