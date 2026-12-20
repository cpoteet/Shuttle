import AppKit
import ShuttleCore

public struct ComposerPasteTarget {
    let draft: ComposerDraft
    let intake: AttachmentIntake
    let onExtraFolder: (URL) -> Void

    public init(draft: ComposerDraft, intake: AttachmentIntake, onExtraFolder: @escaping (URL) -> Void) {
        self.draft = draft
        self.intake = intake
        self.onExtraFolder = onExtraFolder
    }
}

/// Follows the window in its responder chain; see docs/notes/implementation-notes.md#main-window
public final class ComposerPasteFallback: NSResponder, NSMenuItemValidation {
    public var target: () -> ComposerPasteTarget? = { nil }
    let pasteboard: NSPasteboard

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Once per window; a second call keeps the first.
    public func install(in window: NSWindow) {
        var responder = window.nextResponder
        while let next = responder {
            if next === self { return }
            responder = next.nextResponder
        }
        nextResponder = window.nextResponder
        window.nextResponder = self
    }

    @objc public func paste(_ sender: Any?) {
        guard let target = target() else { return }
        let draft = target.draft
        if draft.paste(from: pasteboard, intake: target.intake, onExtraFolder: target.onExtraFolder) { return }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return }
        draft.text += text
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(paste(_:)) else { return true }
        return target() != nil && (ComposerPasteboard.content(of: pasteboard, for: .paste) != nil
            || pasteboard.string(forType: .string) != nil)
    }
}
