import AppKit
import SwiftUI

public nonisolated enum ComposerMenu: Hashable, Sendable {
    case plus(PlusMenuSide? = nil)
    case permissionModes
    case model
    case folder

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
    case permissionModes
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
        .background(Color(nsColor: .textBackgroundColor), in: ComposerLook.menuShape)
        .overlay(ComposerLook.menuShape.strokeBorder(ShuttleTheme.hairline, lineWidth: 1))
        .clipShape(ComposerLook.menuShape)
    }
}

struct MenuRowStyle: ButtonStyle {
    var isHighlighted = false
    var verticalPadding: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, isHighlighted: isHighlighted, verticalPadding: verticalPadding)
    }

    private struct Row: View {
        let configuration: Configuration
        let isHighlighted: Bool
        let verticalPadding: CGFloat
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 13))
                .foregroundStyle(isEnabled ? Color.primary : ShuttleTheme.tertiaryText)
                .padding(.horizontal, 10)
                .padding(.vertical, verticalPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(fill, in: ComposerLook.rowShape)
                .contentShape(ComposerLook.rowShape)
                .onHover { isHovered = $0 }
        }

        private var fill: Color {
            guard isEnabled else { return .clear }
            if configuration.isPressed { return ComposerLook.pressedFill }
            return isHovered || isHighlighted ? ComposerLook.hoverFill : .clear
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

struct MenuSectionHeader: View {
    let title: String
    var top: CGFloat = 6

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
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
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(ShuttleTheme.accent)
            .frame(width: 14)
            .accessibilityHidden(true)
    }
}

struct MenuTrailingText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(ShuttleTheme.secondaryText)
    }
}

struct MenuChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .semibold))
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
}

// MARK: - Panel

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
            hosting.rootView = root
            refit()
            return
        }
        if let other = Self.open, other !== self { other.close() }

        let hosting = MenuHostingView(rootView: root)
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.onResize = { [weak self] in self?.scheduleRefit() }
        let panel = MenuPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                              defer: true)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.appearance = parent.effectiveAppearance
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        Self.open = self

        refit()
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        watch(parent)
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard panel != nil, event.type == .keyDown else { return false }
        if event.keyCode == 53 {
            onDismiss()
            return true
        }
        let press = MenuKeyPress(characters: event.charactersIgnoringModifiers ?? "",
                                 modifiers: event.modifierFlags.intersection(.deviceIndependentFlagsMask))
        return onKey?(press) ?? false
    }

    private func watch(_ parent: NSWindow) {
        let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MenuPanelController.handle(event) ? nil : event
        }
        let clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            self?.clicked(event) ?? event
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

    private func refit() {
        guard let panel, let hosting, let anchor, let parent = anchor.window else { return }
        var rect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        rect.origin.x -= reach.leading
        rect.size.width += reach.leading
        rect.size.height += reach.top
        let frame = MenuPlacement.frame(size: hosting.fittingSize, anchor: rect, edge: edge, gap: gap,
                                        visible: (parent.screen ?? NSScreen.main)?.visibleFrame)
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
