// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/IMETextView.swift, Apache License 2.0. Changed: one key callback, paste and drop through the box, digit keys, grows from 1 to 8 lines, Shift-Return at the selection.
import AppKit
import SwiftUI

enum ComposerKey: Equatable {
    case send
    case up
    case down
    case right
    case tab
    case escape
    case commandPeriod
    case digit(Int)
}

/// See docs/notes/implementation-notes.md#composer
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    /// A new value asks the view to take focus.
    var focusRequest: Int
    /// true when the key was used; the flag marks a held key's repeats.
    var onKey: (ComposerKey, Bool) -> Bool
    /// true when the pasteboard brought files or an image.
    var onPasteboard: (NSPasteboard, ComposerPasteboard.Use) -> Bool

    static let font = NSFont.systemFont(ofSize: 14.5)
    static let maxLines = 8
    static let verticalInset: CGFloat = 7
    static let lineFragmentPadding: CGFloat = 0
    private static let measuredCharacters = 3000

    static var lineHeight: CGFloat {
        NSLayoutManager().defaultLineHeight(for: font)
    }

    /// The view's height for `text` at `width`: 1 to `maxLines` lines and the insets.
    static func height(for text: String, width: CGFloat) -> CGFloat {
        let measured = text.count > measuredCharacters ? String(text.prefix(measuredCharacters)) : text
        let storage = NSTextStorage(string: measured, attributes: [.font: font])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: max(width, 1), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = lineFragmentPadding
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container).height
        let lines = min(max(used, lineHeight), lineHeight * CGFloat(maxLines))
        return ceil(lines + verticalInset * 2)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.font = Self.font
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.textContainerInset = NSSize(width: 0, height: Self.verticalInset)
        textView.textContainer?.lineFragmentPadding = Self.lineFragmentPadding
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.setAccessibilityLabel("Message")

        let scrollView = NSScrollView()
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.documentView = textView

        apply(to: textView, isEnabled: context.environment.isEnabled)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? ComposerNSTextView else { return }
        context.coordinator.text = $text
        apply(to: textView, isEnabled: context.environment.isEnabled)
        if !textView.hasMarkedText(), context.coordinator.lastAppliedText != text {
            textView.string = text
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            context.coordinator.lastAppliedText = text
        }
        if textView.placeholder != placeholder { textView.placeholder = placeholder }
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async {
                guard textView.isEditable, let window = textView.window, window.firstResponder !== textView
                else { return }
                window.makeFirstResponder(textView)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = proposal.width ?? nsView.bounds.width
        return CGSize(width: width, height: Self.height(for: text, width: width))
    }

    private func apply(to textView: ComposerNSTextView, isEnabled: Bool) {
        textView.onKey = onKey
        textView.onPasteboard = onPasteboard
        if textView.isEditable != isEnabled { textView.isEditable = isEnabled }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var lastAppliedText = ""
        var lastFocusRequest: Int?

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView, !textView.hasMarkedText() else { return }
            let current = textView.string
            lastAppliedText = current
            if text.wrappedValue != current { text.wrappedValue = current }
        }
    }
}

private final class ComposerNSTextView: NSTextView {
    var onKey: (ComposerKey, Bool) -> Bool = { _, _ in false }
    var onPasteboard: (NSPasteboard, ComposerPasteboard.Use) -> Bool = { _, _ in false }

    var placeholder = "" {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0),
                             y: textContainerInset.height)
        placeholder.draw(at: origin, withAttributes: [
            .font: font ?? ComposerTextView.font,
            .foregroundColor: NSColor.placeholderTextColor,
        ])
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn, modifiers.contains(.shift) {
            commitMarkedText()
            insertNewlineIgnoringFieldEditor(nil)
            return
        }
        if isEditable, !hasMarkedText(), modifiers.isDisjoint(with: [.command, .control, .option]),
           let characters = event.charactersIgnoringModifiers, characters.count == 1,
           let digit = Int(characters), (1...9).contains(digit), onKey(.digit(digit), event.isARepeat) {
            return
        }
        super.keyDown(with: event)
    }

    override func doCommand(by selector: Selector) {
        guard isEditable else { return super.doCommand(by: selector) }
        let event = NSApp.currentEvent
        let isRepeat = event?.type == .keyDown && event?.isARepeat == true
        switch selector {
        case #selector(insertNewline(_:)):
            _ = onKey(.send, isRepeat)
            return
        case #selector(insertTab(_:)):
            if onKey(.tab, isRepeat) { return }
        case #selector(moveUp(_:)):
            if onKey(.up, isRepeat) { return }
        case #selector(moveDown(_:)):
            if onKey(.down, isRepeat) { return }
        case #selector(moveRight(_:)):
            if onKey(.right, isRepeat) { return }
        case #selector(cancelOperation(_:)):
            let isCommandPeriod = event?.modifierFlags.contains(.command) == true
            _ = onKey(isCommandPeriod ? .commandPeriod : .escape, isRepeat)
            return
        default:
            break
        }
        super.doCommand(by: selector)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), ComposerPasteboard.content(of: .general, for: .paste) != nil {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any?) {
        if onPasteboard(.general, .paste) { return }
        super.paste(sender)
    }

    // MARK: - Drop

    private func takesDrop(_ sender: any NSDraggingInfo) -> Bool {
        ComposerPasteboard.content(of: sender.draggingPasteboard, for: .drop) != nil
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        takesDrop(sender) ? .copy : super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        takesDrop(sender) ? .copy : super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if takesDrop(sender) { return onPasteboard(sender.draggingPasteboard, .drop) }
        return super.performDragOperation(sender)
    }

    private func commitMarkedText() {
        guard hasMarkedText() else { return }
        let range = markedRange()
        guard range.location != NSNotFound, range.length > 0, let storage = textStorage,
              NSMaxRange(range) <= (storage.string as NSString).length
        else { return }
        insertText((storage.string as NSString).substring(with: range), replacementRange: range)
    }
}
