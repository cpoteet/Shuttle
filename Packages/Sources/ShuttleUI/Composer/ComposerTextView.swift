// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/IMETextView.swift, Apache License 2.0. Changed: one key callback, paste and drop through the box, digit keys, grows from 1 to 8 lines, Shift-Return at the selection.
import AppKit
import ShuttleCore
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
    var draft: ComposerDraft
    /// The draft's; a value, so SwiftUI measures the view again when it changes.
    var text: String
    var skillNames: Set<String>
    var placeholder: String
    /// A new value asks the view to take focus.
    var focusRequest: Int
    /// true when the key was used; the flag marks a held key's repeats.
    var onKey: (ComposerKey, Bool) -> Bool
    /// true when the pasteboard brought files or an image.
    var onPasteboard: (NSPasteboard, ComposerPasteboard.Use) -> Bool
    /// The leading edge of the "/" of the word at the cursor, in the view's own points.
    var onSlash: (CGFloat) -> Void

    static let font = NSFont.systemFont(ofSize: TypeSize.reading)
    static let skillColor = NSColor(ActivityPalette.link)
    static let plainColor = NSColor(ActivityPalette.text)
    static let plainAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: plainColor]
    static let maxLines = 8
    static let verticalInset: CGFloat = 7
    static let lineFragmentPadding: CGFloat = 0
    private static let measuredCharacters = 3000

    static let lineHeight = NSLayoutManager().defaultLineHeight(for: font)

    private static var lastMeasured: (text: String, width: CGFloat, height: CGFloat)?

    /// The view's height for `text` at `width`: 1 to `maxLines` lines and the insets. Asked several times a keystroke.
    static func height(for text: String, width: CGFloat) -> CGFloat {
        if let lastMeasured, lastMeasured.width == width, lastMeasured.text == text { return lastMeasured.height }
        let height = measuredHeight(for: text, width: width)
        lastMeasured = (text, width, height)
        return height
    }

    private static func measuredHeight(for text: String, width: CGFloat) -> CGFloat {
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
        Coordinator(draft: draft, onSlash: onSlash)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.font = Self.font
        textView.textColor = Self.plainColor
        textView.insertionPointColor = Self.plainColor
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
        textView.onFocusLost = { [coordinator = context.coordinator] in coordinator.draft.closeListUntilTyping() }
        context.coordinator.show(textView)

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
        let coordinator = context.coordinator
        coordinator.draft = draft
        coordinator.onSlash = onSlash
        apply(to: textView, isEnabled: context.environment.isEnabled)
        if !textView.hasMarkedText(), coordinator.shownText != draft.text {
            coordinator.applyDraft(to: textView)
        }
        if coordinator.skillNames != skillNames {
            coordinator.skillNames = skillNames
            coordinator.colorSkills(in: textView)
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
        var draft: ComposerDraft
        var onSlash: (CGFloat) -> Void
        var skillNames: Set<String> = []
        private(set) var shownText = ""
        var lastFocusRequest: Int?
        private var isApplying = false

        init(draft: ComposerDraft, onSlash: @escaping (CGFloat) -> Void) {
            self.draft = draft
            self.onSlash = onSlash
        }

        // MARK: - From the draft

        /// The first text, which undo can't remove.
        func show(_ textView: NSTextView) {
            isApplying = true
            defer { isApplying = false }
            textView.string = draft.text
            shownText = draft.text
            select(draft.selection, in: textView)
            draft.closeListUntilTyping()
        }

        /// As an edit of what differs, so undo keeps working across it.
        func applyDraft(to textView: NSTextView) {
            isApplying = true
            defer { isApplying = false }
            let edit = TextEdit(from: textView.string, to: draft.text)
            textView.breakUndoCoalescing()
            _ = textView.shouldChangeText(in: edit.range, replacementString: edit.replacement)
            textView.textStorage?.replaceCharacters(
                in: edit.range, with: NSAttributedString(string: edit.replacement,
                                                         attributes: ComposerTextView.plainAttributes))
            textView.didChangeText()
            textView.breakUndoCoalescing()
            shownText = draft.text
            select(draft.selection, in: textView)
            DispatchQueue.main.async { [weak self, weak textView] in
                if let textView { self?.reportSlash(in: textView) }
            }
        }

        private func select(_ selection: NSRange, in textView: NSTextView) {
            let length = (textView.string as NSString).length
            let location = min(selection.location, length)
            textView.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
        }

        // MARK: - From the text view

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            report(textView)
            colorSkills(in: textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            report(textView)
        }

        private func report(_ textView: NSTextView) {
            guard !isApplying, !textView.hasMarkedText() else { return }
            shownText = textView.string
            draft.typed(shownText, selection: textView.selectedRange())
            if textView.window?.firstResponder !== textView { draft.closeListUntilTyping() }
            reportSlash(in: textView)
        }

        private func reportSlash(in textView: NSTextView) {
            guard let window = textView.window,
                  let token = SlashToken.at(textView.selectedRange(), in: textView.string) else { return }
            let slash = NSRange(location: token.range.location, length: 1)
            let onScreen = textView.firstRect(forCharacterRange: slash, actualRange: nil)
            onSlash(textView.convert(window.convertFromScreen(onScreen), from: nil).minX)
        }

        // MARK: - Color

        func colorSkills(in textView: NSTextView) {
            guard !textView.hasMarkedText(), let storage = textView.textStorage else { return }
            let text = textView.string
            let wanted = SkillMentions.find(in: text, names: skillNames).map { NSRange($0.range, in: text) }
            let whole = NSRange(location: 0, length: storage.length)
            var colored: [NSRange] = []
            storage.enumerateAttribute(.foregroundColor, in: whole) { color, range, _ in
                if color as? NSColor == ComposerTextView.skillColor { colored.append(range) }
            }
            guard colored != wanted else { return }
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: ComposerTextView.plainColor, range: whole)
            for range in wanted {
                storage.addAttribute(.foregroundColor, value: ComposerTextView.skillColor, range: range)
            }
            storage.endEditing()
        }
    }
}

private final class ComposerNSTextView: NSTextView {
    var onKey: (ComposerKey, Bool) -> Bool = { _, _ in false }
    var onPasteboard: (NSPasteboard, ComposerPasteboard.Use) -> Bool = { _, _ in false }
    var onFocusLost: () -> Void = {}

    /// The key last pressed here and not released; a digit that a menu or a card used is not it.
    private var heldKey: UInt16?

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
            .foregroundColor: NSColor(ActivityPalette.muted),
        ])
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onFocusLost()
        return true
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == heldKey { heldKey = nil }
        super.keyUp(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !event.isARepeat {
            heldKey = event.keyCode
        } else if event.keyCode != heldKey, event.charactersIgnoringModifiers.flatMap(Int.init) != nil {
            return
        }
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
            heldKey = nil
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
        if item.action == #selector(paste(_:)), isEditable, ComposerPasteboard.content(of: .general, for: .paste) != nil {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any?) {
        if isEditable, onPasteboard(.general, .paste) { return }
        super.paste(sender)
    }

    // MARK: - Drop

    private func takesDrop(_ sender: any NSDraggingInfo) -> Bool {
        isEditable && ComposerPasteboard.content(of: sender.draggingPasteboard, for: .drop) != nil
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
