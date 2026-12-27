import AppKit
import SwiftUI

/// Arrows, Return and Escape come as commands, so an input method that is composing keeps them.
struct SearchField: NSViewRepresentable {
    enum Command { case up, down, open, close }

    @Binding var text: String
    /// A change selects what is there.
    let selectRequest: Int
    let onCommand: (Command) -> Void

    static let placeholder = "Search titles and conversations"

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusedField()
        field.delegate = context.coordinator
        field.stringValue = text
        field.placeholderAttributedString = NSAttributedString(string: Self.placeholder, attributes: [
            .font: NSFont.systemFont(ofSize: TypeSize.reading), .foregroundColor: NSColor(ActivityPalette.muted),
        ])
        field.font = .systemFont(ofSize: TypeSize.reading)
        field.textColor = NSColor(ActivityPalette.text)
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.usesSingleLineMode = true
        field.setAccessibilityLabel(Self.placeholder)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        if coordinator.shown.selectRequest != selectRequest { field.selectText(nil) }
        coordinator.shown = self
        if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var shown: SearchField

        init(_ shown: SearchField) { self.shown = shown }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { shown.text = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): shown.onCommand(.up)
            case #selector(NSResponder.moveDown(_:)): shown.onCommand(.down)
            case #selector(NSResponder.insertNewline(_:)): shown.onCommand(.open)
            case #selector(NSResponder.cancelOperation(_:)): shown.onCommand(.close)
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): break
            default: return false
            }
            return true
        }
    }

    private final class FocusedField: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
    }
}
