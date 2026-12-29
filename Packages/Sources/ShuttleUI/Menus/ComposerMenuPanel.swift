import AppKit
import SwiftUI

public nonisolated enum ComposerMenu: Hashable, Sendable {
    case plus(PlusMenuSide? = nil)
    case permissionModes
    case model
    case folder
    case context

    var isPlus: Bool {
        if case .plus = self { return true }
        return false
    }

    var plusSide: PlusMenuSide? {
        if case .plus(let side) = self { return side }
        return nil
    }
}

public nonisolated enum PlusMenuSide: Hashable, Sendable {
    case toolServers
    case slashCommands
}

// MARK: - Look

/// A menu's card; the panel's window shadow follows its shape.
struct ComposerMenuCard<Content: View>: View {
    let width: CGFloat?
    var padding: CGFloat = 6
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(padding)
        .frame(width: width, alignment: .leading)
        .foregroundStyle(ActivityPalette.text)
        .background(ActivityPalette.card, in: ComposerLook.menuShape)
        .overlay(ComposerLook.menuShape.strokeBorder(ShuttleTheme.hairline, lineWidth: 1))
        .clipShape(ComposerLook.menuShape)
    }
}

struct MenuRowStyle: ButtonStyle {
    var isHighlighted = false
    /// The choice in effect.
    var isCurrent = false
    var verticalPadding: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, isHighlighted: isHighlighted, isCurrent: isCurrent,
            verticalPadding: verticalPadding)
    }

    private struct Row: View {
        let configuration: Configuration
        let isHighlighted: Bool
        let isCurrent: Bool
        let verticalPadding: CGFloat
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.menuHighlightsPointer) private var highlightsPointer

        var body: some View {
            configuration.label
                .font(.system(size: TypeSize.body))
                .foregroundStyle(isEnabled ? ActivityPalette.text : ShuttleTheme.tertiaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, verticalPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoverFill(fill, in: ComposerLook.rowShape, isHovered: isHovered)
                .contentShape(ComposerLook.rowShape)
                .onHover { isHovered = $0 }
        }

        private var fill: Color {
            guard isEnabled else { return .clear }
            let isMarked = (isHovered && highlightsPointer) || isHighlighted || configuration.isPressed
            if isCurrent { return isMarked ? ActivityPalette.returnChoiceHover : ActivityPalette.returnChoice }
            if configuration.isPressed { return ComposerLook.pressedFill }
            return isMarked ? ComposerLook.hoverFill : .clear
        }
    }
}

struct MenuDivider: View {
    var body: some View {
        Rectangle()
            .fill(ShuttleTheme.hairline.opacity(0.6))
            .frame(height: 1)
            .padding(.vertical, 5)
            .padding(.horizontal, 4)
    }
}

/// Names an agent or a menu; `MenuSectionHeader` names a group of rows.
struct MenuTitle: View {
    let title: String
    var top: CGFloat = 6

    var body: some View {
        Text(title)
            .font(.heading(TypeSize.body))
            .padding(EdgeInsets(top: top, leading: 10, bottom: 3, trailing: 10))
            .accessibilityAddTraits(.isHeader)
    }
}

struct MenuSectionHeader: View {
    let title: String
    var top: CGFloat = 6

    var body: some View {
        Text(title)
            .font(.system(size: TypeSize.small, weight: .semibold))
            .kerning(0.4)
            .textCase(.uppercase)
            .foregroundStyle(ShuttleTheme.secondaryText)
            .padding(EdgeInsets(top: top, leading: 10, bottom: 2, trailing: 10))
            .accessibilityAddTraits(.isHeader)
    }
}

struct MenuCheck: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.symbol(11, .semibold))
            .foregroundStyle(ShuttleTheme.accent)
            .frame(width: 14)
            .accessibilityHidden(true)
    }
}

struct MenuTrailingText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: TypeSize.small))
            .foregroundStyle(ShuttleTheme.secondaryText)
    }
}

struct MenuChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.symbol(9, .semibold))
            .foregroundStyle(ShuttleTheme.secondaryText)
            .accessibilityHidden(true)
    }
}

// MARK: - Placement

nonisolated enum MenuPlacement {
    /// Above the anchor, flush with its leading or trailing edge; below it when there is no room above.
    static func frame(size: CGSize, anchor: CGRect, edge: HorizontalEdge, gap: CGFloat, visible: CGRect?) -> CGRect {
        var x = edge == .leading ? anchor.minX : anchor.maxX - size.width
        var y = anchor.maxY + gap
        if let visible {
            x = max(visible.minX, min(x, visible.maxX - size.width))
            if y + size.height > visible.maxY { y = anchor.minY - gap - size.height }
        }
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// The height a menu can grow to and stay above its anchor, or below one with little room above.
    static func room(anchor: CGRect, gap: CGFloat, visible: CGRect?) -> CGFloat {
        guard let visible else { return .infinity }
        let above = visible.maxY - anchor.maxY - gap
        return above >= 240 ? above : max(above, anchor.minY - gap - visible.minY)
    }
}

// MARK: - Panel

extension EnvironmentValues {
    /// The height a menu may take in its panel.
    @Entry var menuRoom: CGFloat = .infinity
    /// False while the arrow keys mark a row, so a menu shows one highlight.
    @Entry var menuHighlightsPointer = true
}

extension View {
    /// Shows `content` in a panel above this view; `reach` stretches the anchor up and toward the leading side.
    func composerMenu<Content: View>(isPresented: Bool, edge: HorizontalEdge, gap: CGFloat = 4,
                                     reach: EdgeInsets = EdgeInsets(), onDismiss: @escaping () -> Void,
                                     onKey: ((MenuKeyPress) -> Bool)? = nil,
                                     @ViewBuilder content: () -> Content) -> some View {
        background(MenuAnchor(isPresented: isPresented, edge: edge, gap: gap, reach: reach, onDismiss: onDismiss,
                              onKey: onKey, content: content()))
    }
}

private struct MenuAnchor<Content: View>: NSViewRepresentable {
    let isPresented: Bool
    let edge: HorizontalEdge
    let gap: CGFloat
    let reach: EdgeInsets
    let onDismiss: () -> Void
    let onKey: ((MenuKeyPress) -> Bool)?
    let content: Content

    func makeNSView(context: Context) -> NSView { NSView() }

    func makeCoordinator() -> MenuPanelController { MenuPanelController() }

    func updateNSView(_ view: NSView, context: Context) {
        let controller = context.coordinator
        controller.anchor = view
        controller.edge = edge
        controller.gap = gap
        controller.reach = reach
        controller.onDismiss = onDismiss
        controller.onKey = onKey
        controller.update(isPresented: isPresented, root: AnyView(content.fixedSize()))
    }

    static func dismantleNSView(_ view: NSView, coordinator: MenuPanelController) {
        coordinator.close()
    }
}

// See docs/notes/implementation-notes.md#composer-menus
final class MenuPanelController {
    private static weak var open: MenuPanelController?
    private static let rise: CGFloat = 5

    weak var anchor: NSView?
    var edge: HorizontalEdge = .leading
    var gap: CGFloat = 4
    var reach = EdgeInsets()
    var onDismiss: () -> Void = {}
    var onKey: ((MenuKeyPress) -> Bool)?

    private var panel: MenuPanel?
    private var hosting: MenuHostingView?
    private var root = AnyView(EmptyView())
    private var wantsOpen = false
    private var retryScheduled = false
    private var refitScheduled = false
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    /// Runs a key press through the open menu, as its key monitor does; true when the menu used it.
    static func handle(_ event: NSEvent) -> Bool {
        open?.handle(event) ?? false
    }

    static func dismissOpen(in window: NSWindow) {
        if let open, open.panel?.parent === window { open.onDismiss() }
    }

    func update(isPresented: Bool, root: AnyView) {
        self.root = root
        wantsOpen = isPresented
        if isPresented { show() } else { close() }
    }

    func close() {
        wantsOpen = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if Self.open === self { Self.open = nil }
        guard let panel else { return }
        let wasKey = panel.isKeyWindow
        let parent = panel.parent
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
        hosting = nil
        if wasKey { parent?.makeKey() }
    }

    private func show() {
        guard let anchor, let parent = anchor.window else {
            guard !retryScheduled else { return }
            retryScheduled = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                retryScheduled = false
                if wantsOpen { show() }
            }
            return
        }
        if let hosting {
            hosting.rootView = sizedRoot
            refit()
            return
        }
        if let other = Self.open, other !== self { other.close() }

        let hosting = MenuHostingView(rootView: sizedRoot)
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.onResize = { [weak self] in self?.scheduleRefit() }
        let panel = MenuPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                              defer: true)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.appearance = parent.appearance
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        Self.open = self

        refit()
        panel.alphaValue = 0
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        enter(panel)
        watch(parent)
    }

    /// The panel is in place and takes clicks and keys from the start; only its picture moves.
    private func enter(_ panel: NSPanel) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.quick.rawValue
            context.timingFunction = .shuttle
            panel.animator().alphaValue = 1
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let rise = CABasicAnimation(keyPath: "transform.translation.y")
        rise.fromValue = -Self.rise
        rise.toValue = 0
        rise.duration = Motion.quick.rawValue
        rise.timingFunction = .shuttle
        panel.contentView?.layer?.add(rise, forKey: "enter")
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard panel != nil, event.type == .keyDown else { return false }
        if event.keyCode == 53 {
            onDismiss()
            return true
        }
        let press = MenuKeyPress(characters: event.charactersIgnoringModifiers ?? "",
                                 modifiers: event.modifierFlags.intersection(.deviceIndependentFlagsMask),
                                 isRepeat: event.isARepeat)
        return onKey?(press) ?? false
    }

    private func watch(_ parent: NSWindow) {
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === panel || event.window === panel?.parent else { return event }
            return MenuPanelController.handle(event) ? nil : event
        }
        let clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            guard let self else { return event }
            return clicked(event)
        }
        monitors = [keys, clicks].compactMap { $0 }
        let center = NotificationCenter.default
        let dismiss: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.onDismiss() }
        }
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main,
                               using: dismiss),
            center.addObserver(forName: NSWindow.didResizeNotification, object: parent, queue: .main, using: dismiss),
            center.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main, using: dismiss),
        ]
    }

    /// A click outside the menu closes it; a click on its own chip only closes it, so the chip doesn't reopen it.
    private func clicked(_ event: NSEvent) -> NSEvent? {
        guard let panel, event.window !== panel else { return event }
        let onAnchor = anchor.map { anchor in
            event.window === anchor.window && anchor.convert(anchor.bounds, to: nil).contains(event.locationInWindow)
        } ?? false
        onDismiss()
        return onAnchor ? nil : event
    }

    private func scheduleRefit() {
        guard !refitScheduled else { return }
        refitScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            refitScheduled = false
            refit()
        }
    }

    private var sizedRoot: AnyView {
        let room = place.map { MenuPlacement.room(anchor: $0.anchor, gap: gap, visible: $0.visible) } ?? .infinity
        return AnyView(root.environment(\.menuRoom, room))
    }

    /// The anchor on screen, with its reach, and the part of the screen a menu can use.
    private var place: (anchor: CGRect, visible: CGRect?)? {
        guard let anchor, let parent = anchor.window else { return nil }
        var rect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        rect.origin.x -= reach.leading
        rect.size.width += reach.leading
        rect.size.height += reach.top
        return (rect, (parent.screen ?? NSScreen.main)?.visibleFrame)
    }

    private func refit() {
        guard let panel, let hosting, let place else { return }
        let frame = MenuPlacement.frame(size: hosting.fittingSize, anchor: place.anchor, edge: edge, gap: gap,
                                        visible: place.visible)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.invalidateShadow()
    }
}

final class MenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// Keys the menu doesn't use are dropped quietly rather than beeping.
    override func keyDown(with event: NSEvent) {}
}

final class MenuHostingView: NSHostingView<AnyView> {
    var onResize: (() -> Void)?

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onResize?()
    }
}
