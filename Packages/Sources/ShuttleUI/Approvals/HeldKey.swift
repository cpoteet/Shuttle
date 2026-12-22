import AppKit
import SwiftUI

// See docs/notes/implementation-notes.md#approvals-without-a-folder
struct HeldKey {
    var pressed: () -> UInt16? = {
        guard let event = NSApp?.currentEvent, event.type == .keyDown else { return nil }
        return event.keyCode
    }
    var isDown: (UInt16) -> Bool = { CGEventSource.keyState(.combinedSessionState, key: $0) }
    var limit = Duration.seconds(3)

    /// Whether `key` came up within `limit`; false also when the task is cancelled.
    func release(of key: UInt16?) async -> Bool {
        guard let key else { return true }
        let end = ContinuousClock.now + limit
        while isDown(key) {
            guard !Task.isCancelled, ContinuousClock.now < end else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}

extension EnvironmentValues {
    @Entry var heldKey = HeldKey()
}
