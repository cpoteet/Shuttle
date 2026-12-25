import AppKit
import ShuttleCore
import SwiftUI

public enum ApprovalKey: Equatable, Sendable {
    case digit(Int)
    case confirm
    case cancel
    case tab
    case previous
    case next

    /// Reads an unmodified key as `NSEvent.charactersIgnoringModifiers` or `KeyPress.characters` give it.
    public init?(characters: String) {
        switch characters {
        case "\r", "\u{3}": self = .confirm
        case "\u{1B}": self = .cancel
        case "\t": self = .tab
        case "\u{F702}": self = .previous
        case "\u{F703}": self = .next
        default:
            guard characters.count == 1, let digit = Int(characters), (1...9).contains(digit) else { return nil }
            self = .digit(digit)
        }
    }

    init?(_ press: KeyPress) {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return nil }
        switch press.key {
        case .return: self = .confirm
        case .escape: self = .cancel
        case .tab: self = .tab
        case .leftArrow: self = .previous
        case .rightArrow: self = .next
        default: self.init(characters: press.characters)
        }
    }
}

@MainActor
public final class ApprovalKeyRouter {
    private let settleTime: Duration
    private let now: () -> ContinuousClock.Instant
    private var owner: String?
    private var handler: ((ApprovalKey) -> Bool)?
    private var attachedAt: ContinuousClock.Instant?

    var hasCard: Bool { handler != nil }

    public init(settleTime: Duration = .milliseconds(300),
                now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.settleTime = settleTime
        self.now = now
    }

    // See docs/notes/implementation-notes.md#approval-cards
    public func handle(_ key: ApprovalKey, isRepeat: Bool) -> Bool {
        guard let handler else { return false }
        if isRepeat { return true }
        if let attachedAt, now() - attachedAt < settleTime { return false }
        return handler(key)
    }

    func attach(_ owner: String, _ handler: @escaping (ApprovalKey) -> Bool) {
        if self.owner != owner { attachedAt = now() }
        self.owner = owner
        self.handler = handler
    }

    func detach(_ owner: String) {
        guard self.owner == owner else { return }
        self.owner = nil
        handler = nil
    }
}

public struct ApprovalView: View {
    private let request: ApprovalRequest
    private let agentName: String
    private let call: ToolCall?
    private let folder: URL?
    private let keys: ApprovalKeyRouter?
    private let chooseFolder: () async -> URL?
    private let respond: (ApprovalDecision) -> Void

    /// `folder`: the one paths are shown from.
    /// `call` is the thread's tool call behind the request, for its kind and full input.
    public init(request: ApprovalRequest, agentName: String, call: ToolCall? = nil, folder: URL? = nil,
                keys: ApprovalKeyRouter? = nil,
                chooseFolder: @escaping () async -> URL? = { nil }, respond: @escaping (ApprovalDecision) -> Void) {
        self.request = request
        self.agentName = agentName
        self.call = call
        self.folder = folder
        self.keys = keys
        self.chooseFolder = chooseFolder
        self.respond = respond
    }

    public var body: some View {
        Group {
            switch request.kind {
            case .tool(let name, let summary, let detail, let sessionRule, let switchMode):
                PermissionCard(id: request.id, name: name, summary: summary, detail: detail, sessionRule: sessionRule,
                               switchMode: switchMode, requester: request.requester, call: call, agentName: agentName,
                               keys: keys, place: request.place, link: request.link,
                               changes: ProposedChangeRows.files(request.changes, in: folder),
                               takesNote: request.takesNote && request.requester == nil, chooseFolder: chooseFolder,
                               respond: respond)
            case .questions(let questions):
                QuestionCard(id: request.id, questions: questions, requester: request.requester, keys: keys,
                             respond: respond)
            case .plan(let text, let approvals):
                PlanCard(id: request.id, text: text, approvals: approvals, agentName: agentName, keys: keys,
                         respond: respond)
            }
        }
        .id(request.id)
        .frame(maxWidth: 680, alignment: .leading)
    }
}

// MARK: - Shared look

enum ApprovalLook {
    static let titleFont = Font.heading(TypeSize.reading)
    static let bodyFont = Font.system(size: TypeSize.body)
    static let detailFont = Font.system(size: TypeSize.small)
    static let hintFont = Font.system(size: TypeSize.small)
    static let codeFont = Font.system(size: TypeSize.code, design: .monospaced)
    static let rowShape = Corner.shape(Corner.row)
    static let blockShape = Corner.shape(Corner.block)
    static let plan = BlockLimits(floor: 100, cap: 360)
    static let question = BlockLimits(floor: 100, cap: 360)
    static let command = BlockLimits(floor: ceil(codeLineHeight * 4 + 16), cap: ceil(codeLineHeight * 8 + 16))
    static let changes = BlockLimits(floor: command.floor + 28, cap: command.cap + 28)
    static let input = BlockLimits(floor: 60, cap: 200)
    private static let codeLineHeight = NSLayoutManager()
        .defaultLineHeight(for: .monospacedSystemFont(ofSize: TypeSize.code, weight: .regular))
    static let border = ShuttleTheme.hairline

    static func scrollHint(for text: String) -> String {
        let count = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
        return count > 1 ? "\(count) lines. Scroll to read them all." : "Scroll to read all of it."
    }

    static func askedBy(_ requester: String) -> String { "Asked by \(requester)" }

    static func inlineCode(_ text: String) -> AttributedString {
        var result = AttributedString()
        for (index, part) in text.split(separator: "`", omittingEmptySubsequences: false).enumerated() {
            var piece = AttributedString(String(part))
            if index.isMultiple(of: 2) {
                piece.font = bodyFont
            } else {
                piece.font = codeFont
                piece.backgroundColor = ShuttleTheme.inlineCodeBackground
            }
            result += piece
        }
        return result
    }
}

struct BlockLimits {
    let floor: CGFloat
    let cap: CGFloat
}

/// Its content at natural height up to `cap`, scrolling beyond; a short window can take it down to `floor`, no lower.
struct ApprovalScrollBlock<Content: View>: View {
    let limits: BlockLimits
    /// Shown below the content while some of it is out of sight.
    var scrollHint: String?
    @ViewBuilder let content: () -> Content

    @State private var height: CGFloat = 0
    @State private var visibleHeight: CGFloat = 0

    var body: some View {
        let natural = max(height, 1)
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                content()
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(minHeight: min(natural, limits.floor), idealHeight: min(natural, limits.cap),
                   maxHeight: min(natural, limits.cap))
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { visibleHeight = $0 }
            if let scrollHint, visibleHeight > 0, height > visibleHeight + 1 {
                Hairline()
                Text(verbatim: scrollHint)
                    .font(ApprovalLook.hintFont)
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
            }
        }
    }
}

struct ApprovalCardChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(ActivityPalette.text)
            .background(ActivityPalette.card, in: ShuttleTheme.cardShape)
            .overlay(ShuttleTheme.cardShape.strokeBorder(ApprovalLook.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.04), radius: 1, y: 1)
    }
}

struct ApprovalChoiceRow<Trailing: View>: View {
    let key: Character?
    let title: AttributedString
    var subtitle: String?
    var isDefault = false
    var isEnabled = true
    let action: () -> Void
    @ViewBuilder var trailing: () -> Trailing

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    KeyBadge(key: key)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(ApprovalLook.bodyFont)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        if let subtitle, !subtitle.isEmpty {
                            Text(verbatim: subtitle)
                                .font(ApprovalLook.detailFont)
                                .foregroundStyle(ShuttleTheme.secondaryText)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 7)
                .padding(.leading, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            trailing()
        }
        .opacity(isEnabled ? 1 : 0.45)
        .hoverFill(isHovered ? ActivityPalette.menuHover : isDefault ? ActivityPalette.faintFill : .clear,
                   in: ApprovalLook.rowShape, isHovered: isHovered)
        .onHover { isHovered = $0 }
    }
}

extension ApprovalChoiceRow where Trailing == EmptyView {
    init(key: Character?, title: AttributedString, subtitle: String? = nil, isDefault: Bool = false,
         isEnabled: Bool = true, action: @escaping () -> Void) {
        self.init(key: key, title: title, subtitle: subtitle, isDefault: isDefault, isEnabled: isEnabled,
                  action: action) { EmptyView() }
    }
}

struct KeyBadge: View {
    let key: Character?

    var body: some View {
        Text(verbatim: key.map(String.init) ?? "")
            .font(.system(size: TypeSize.small, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(ShuttleTheme.secondaryText)
            .frame(width: 18, height: 18)
            .background(key == nil ? .clear : ActivityPalette.menuHover,
                        in: Corner.shape(Corner.small))
    }
}

struct ApprovalNoteField: View {
    let placeholder: String
    @Binding var text: String
    var isSecret = false

    var body: some View {
        Group {
            if isSecret {
                SecureField(placeholder, text: $text)
            } else {
                TextField(placeholder, text: $text)
            }
        }
        .textFieldStyle(.plain)
        .font(ApprovalLook.bodyFont)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .overlay(ApprovalLook.rowShape.strokeBorder(ApprovalLook.border, lineWidth: 1))
    }
}

extension View {
    func approvalCard() -> some View { modifier(ApprovalCardChrome()) }

    /// Card keys while focus is inside the card; the router covers the empty message box.
    func approvalKeys<Field: Hashable>(id: String, router: ApprovalKeyRouter?, focus: FocusState<Field?>.Binding,
                                       card: Field, handle: @escaping (ApprovalKey) -> Bool) -> some View {
        modifier(ApprovalKeys(id: id, router: router, focus: focus, card: card, handle: handle))
    }
}

private struct ApprovalKeys<Field: Hashable>: ViewModifier {
    let id: String
    let router: ApprovalKeyRouter?
    let focus: FocusState<Field?>.Binding
    let card: Field
    let handle: (ApprovalKey) -> Bool

    @State private var anchor = CardAnchor()

    func body(content: Content) -> some View {
        content
            .background(CardAnchorView(anchor: anchor))
            .focusable()
            .focused(focus, equals: card)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in
                guard !anchor.isEditingText, let key = ApprovalKey(press) else { return .ignored }
                return handle(key) ? .handled : .ignored
            }
            .simultaneousGesture(TapGesture().onEnded {
                if focus.wrappedValue == nil, !anchor.isEditingText { focus.wrappedValue = card }
            })
            .onAppear { router?.attach(id, handle) }
            .onDisappear { router?.detach(id) }
    }
}

/// The card's place in its window, to tell when one of the card's text fields holds the caret.
@MainActor
final class CardAnchor {
    fileprivate weak var view: NSView?

    /// AppKit hands the caret to a clicked field before SwiftUI's focus state hears of it.
    var isEditingText: Bool {
        guard let view, let window = view.window, let editor = window.firstResponder as? NSTextView,
              editor.isFieldEditor, let field = editor.delegate as? NSView, field.window === window else {
            return false
        }
        let fieldFrame = field.convert(field.bounds, to: nil)
        return view.convert(view.bounds, to: nil).contains(NSPoint(x: fieldFrame.midX, y: fieldFrame.midY))
    }
}

private struct CardAnchorView: NSViewRepresentable {
    let anchor: CardAnchor

    func makeNSView(context: Context) -> CardAnchorNSView {
        let view = CardAnchorNSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: CardAnchorNSView, context: Context) {
        anchor.view = view
    }
}

private final class CardAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A key can reach a card twice, from its text field's submit and from the card's own key handler.
final class KeyEventGate {
    private weak var lastEvent: NSEvent?

    func admits() -> Bool {
        guard let event = NSApp?.currentEvent, event.type == .keyDown else { return true }
        if event === lastEvent { return false }
        lastEvent = event
        return true
    }
}
