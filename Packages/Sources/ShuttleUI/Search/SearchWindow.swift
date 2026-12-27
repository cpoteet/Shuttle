import AppKit
import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#search-window
struct SearchWindow: View {
    let search: SessionSearch

    static let width: CGFloat = 500
    private static let resultsHeight: CGFloat = 356

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.symbol(15, .medium))
                    .foregroundStyle(ActivityPalette.value)
                    .accessibilityHidden(true)
                SearchField(text: Binding(get: { search.query }, set: { search.query = $0 }),
                            selectRequest: search.selectRequests, onCommand: run)
            }
            .padding(.horizontal, 16)
            .frame(height: 46)
            Hairline()
            results
                .frame(height: Self.resultsHeight)
            Hairline()
            footer
        }
        .frame(width: Self.width)
        .foregroundStyle(ActivityPalette.text)
        .background(ActivityPalette.card, in: ShuttleTheme.cardShape)
        .overlay(ShuttleTheme.cardShape.strokeBorder(ShuttleTheme.hairline, lineWidth: 1))
        .clipShape(ShuttleTheme.cardShape)
        .accessibilityAddTraits(.isModal)
    }

    @ViewBuilder
    private var results: some View {
        if search.results.isEmpty {
            Text(verbatim: SearchText.nothingFound(search) ?? "")
                .font(.system(size: TypeSize.body))
                .foregroundStyle(ActivityPalette.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if SearchText.isBlank(search.query) { MenuSectionHeader(title: "Recent") }
                        ForEach(search.results) { result in
                            SearchResultRow(result: result, isChosen: result.id == search.chosen) {
                                search.open(result)
                                search.closed()
                            }
                        }
                    }
                    .padding(6)
                }
                .onChange(of: search.chosen) { _, chosen in
                    if let chosen { scroller.scrollTo(chosen) }
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Text(verbatim: SearchText.status(search))
                .monospacedDigit()
            Spacer(minLength: 0)
            Group {
                Text(verbatim: "↑↓ choose")
                Text(verbatim: "↩ open")
                Text(verbatim: "esc close")
            }
            .accessibilityHidden(true)
        }
        .font(.system(size: TypeSize.small))
        .foregroundStyle(ActivityPalette.secondary)
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: 30)
    }

    private func run(_ command: SearchField.Command) {
        switch command {
        case .up: move(by: -1)
        case .down: move(by: 1)
        case .open: Task { if await search.openChosen() { search.closed() } }
        case .close: search.closed()
        }
    }

    private func move(by step: Int) {
        search.move(by: step)
        guard let chosen = search.results.first(where: { $0.id == search.chosen }) else { return }
        AccessibilityNotification.Announcement(chosen.session.title).post()
    }
}

enum SearchText {
    static func isBlank(_ query: String) -> Bool { query.allSatisfy(\.isWhitespace) }

    /// nil while the answer isn't known.
    static func nothingFound(_ search: SessionSearch) -> String? {
        guard search.results.isEmpty, search.progress == nil, let query = search.answeredQuery else { return nil }
        if isBlank(query) { return "No sessions yet" }
        return "No session mentions “\(query.trimmingCharacters(in: .whitespaces))”"
    }

    static func status(_ search: SessionSearch) -> String {
        if let progress = search.progress { return "Reading \(progress.read) of \(progress.of) sessions…" }
        if search.isTitlesOnly { return "Searching titles only" }
        guard let query = search.answeredQuery, !isBlank(query) else { return "" }
        if search.total > search.results.count { return "First \(search.results.count) of \(search.total) sessions" }
        return search.total == 1 ? "1 session" : "\(search.total) sessions"
    }
}

// MARK: - Panel

extension View {
    /// Shows the search over this view, which should fill its window, while it is open.
    public func searchWindow(_ search: SessionSearch) -> some View { modifier(SearchOverWindow(search: search)) }
}

/// Reads whether the search is open in its own body, so opening it doesn't rebuild the window.
private struct SearchOverWindow: ViewModifier {
    let search: SessionSearch

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack {
                    if search.isOpen {
                        Color.black.opacity(0.18)
                            .contentShape(Rectangle())
                            .transition(.opacity)
                            .accessibilityHidden(true)
                    }
                }
                .animation(Motion.quick.fade(), value: search.isOpen)
                .ignoresSafeArea()
            }
            .background(SearchAnchor(search: search, isOpen: search.isOpen, request: search.selectRequests))
    }
}

private struct SearchAnchor: NSViewRepresentable {
    let search: SessionSearch
    let isOpen: Bool
    /// A change gives the search the keys back.
    let request: Int

    func makeNSView(context: Context) -> NSView { NSView() }

    func makeCoordinator() -> SearchPanel { SearchPanel(search: search) }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.anchor = view
        if isOpen { context.coordinator.show(request: request) } else { context.coordinator.close() }
    }

    static func dismantleNSView(_ view: NSView, coordinator: SearchPanel) {
        coordinator.windowGone()
    }
}

// See docs/notes/implementation-notes.md#search-window
/// A window of its own, so nothing typed in it can reach the thread, the message box or an approval.
final class SearchPanel {
    weak var anchor: NSView?
    private let search: SessionSearch
    private var panel: NSPanel?
    private var clicks: Any?
    private var observers: [any NSObjectProtocol] = []
    private var isRetrying = false
    private var lastRequest = 0

    private static let fromTheTop: CGFloat = 64

    init(search: SessionSearch) { self.search = search }

    func show(request: Int) {
        defer { lastRequest = request }
        if let panel {
            if request != lastRequest { panel.makeKeyAndOrderFront(nil) }
            return
        }
        guard let parent = anchor?.window else { return retry() }
        MenuPanelController.dismissOpen(in: parent)
        let hosting = NSHostingView(rootView: SearchWindow(search: search))
        let panel = KeyPanel(contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.appearance = parent.effectiveAppearance
        panel.setAccessibilityLabel("Search Sessions")
        panel.contentView = hosting
        self.panel = panel
        // Its field must take the focus before the first key can come.
        hosting.layoutSubtreeIfNeeded()
        place(in: parent)
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        watch(parent)
    }

    func close() {
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        guard let panel else { return }
        self.panel = nil
        let wasKey = panel.isKeyWindow
        let parent = panel.parent
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        if wasKey { parent?.makeKey() }
    }

    func windowGone() {
        close()
        search.closed()
    }

    /// The view may not be in its window yet.
    private func retry() {
        guard !isRetrying else { return }
        isRetrying = true
        Task { [weak self] in
            guard let self else { return }
            isRetrying = false
            if search.isOpen { show(request: search.selectRequests) }
        }
    }

    private func place(in parent: NSWindow) {
        guard let panel else { return }
        let frame = parent.frame
        panel.setFrameTopLeftPoint(NSPoint(x: (frame.midX - panel.frame.width / 2).rounded(),
                                           y: frame.maxY - Self.fromTheTop))
    }

    private func watch(_ parent: NSWindow) {
        clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] event in
            guard let self, let parent = panel?.parent, let window = event.window,
                  window === parent || window === parent.standardWindowButton(.closeButton)?.window else { return event }
            search.closed()
            return nil
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didResizeNotification, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self, let parent = self.panel?.parent { self.place(in: parent) } }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowGone() }
            },
        ]
    }

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
    }
}
