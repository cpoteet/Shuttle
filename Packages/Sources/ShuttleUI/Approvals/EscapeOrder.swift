import AppKit
import SwiftUI

// See docs/notes/implementation-notes.md#approval-cards
nonisolated enum EscapeOrder {
    enum Step: Equatable { case closeList, panelBack, approval, nothing }

    static func step(isListOpen: Bool, isDetailOpen: Bool, isApprovalOpen: Bool, isRepeat: Bool) -> Step {
        if isListOpen { return .closeList }
        if isRepeat { return .nothing }
        if isDetailOpen { return .panelBack }
        return isApprovalOpen ? .approval : .nothing
    }

    /// Goes back in the panel when that comes first. Anything but `.panelBack` is left for the caller to do.
    @MainActor static func take(isListOpen: Bool = false, isApprovalOpen: Bool, isRepeat: Bool,
                                panelBack: () -> Bool) -> Step {
        func step(isDetailOpen: Bool) -> Step {
            Self.step(isListOpen: isListOpen, isDetailOpen: isDetailOpen, isApprovalOpen: isApprovalOpen,
                      isRepeat: isRepeat)
        }
        let first = step(isDetailOpen: true)
        guard first == .panelBack, !panelBack() else { return first }
        return step(isDetailOpen: false)
    }

    /// Whether an Escape that reached a card is the card's to use.
    @MainActor static func isForTheCard(panelBack: () -> Bool) -> Bool {
        take(isApprovalOpen: true, isRepeat: isHeldKey, panelBack: panelBack) == .approval
    }

    @MainActor static var isHeldKey: Bool {
        guard let event = NSApp?.currentEvent, event.type == .keyDown else { return false }
        return event.isARepeat
    }
}

nonisolated private struct PanelBackKey: EnvironmentKey {
    static var defaultValue: () -> Bool { { false } }
}

extension EnvironmentValues {
    /// true when it went back.
    public var panelBack: () -> Bool {
        get { self[PanelBackKey.self] }
        set { self[PanelBackKey.self] = newValue }
    }
}

extension View {
    /// Lets Escape in this view go back in `details` first.
    public func panelBack(in details: PanelDetails) -> some View {
        environment(\.panelBack) {
            guard details.current != nil else { return false }
            details.back()
            return true
        }
    }
}
