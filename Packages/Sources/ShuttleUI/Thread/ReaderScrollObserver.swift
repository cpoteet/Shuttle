import AppKit
import Carbon.HIToolbox
import SwiftUI

/// What the reader does to a scroll view, never what Shuttle or a layout does to it.
nonisolated enum ReaderScroll: Equatable {
    /// A wheel or trackpad event, before anything moves; slight when it is a resting finger's drift.
    case wheel(up: Bool, isSlight: Bool = false)
    /// A key that scrolls, before anything moves.
    case key
    case moved(by: CGFloat, distanceFromBottom: CGFloat)
    case ended
}

// See docs/notes/implementation-notes.md#following-the-thread
struct ReaderScrollObserver: NSViewRepresentable {
    var ride: EndRide?
    let onScroll: (ReaderScroll) -> Void

    func makeNSView(context: Context) -> ReaderScrollView { ReaderScrollView() }

    func updateNSView(_ view: ReaderScrollView, context: Context) {
        view.onScroll = onScroll
        view.ride = ride
    }
}

final class ReaderScrollView: NSView {
    var onScroll: (ReaderScroll) -> Void = { _ in }
    var ride: EndRide? {
        didSet { ride?.scrollView = scrollView }
    }

    private weak var scrollView: NSScrollView? {
        didSet { ride?.scrollView = scrollView }
    }
    private var offset: CGFloat = 0
    private var previousOffset: CGFloat = 0
    private var observers: [any NSObjectProtocol] = []
    private var monitors: [Any] = []
    private weak var gestureTarget: NSView?
    private static let scrollKeys: Set<Int> = [kVK_PageUp, kVK_PageDown, kVK_Home, kVK_End, kVK_UpArrow, kVK_DownArrow]

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopWatching()
        if window != nil, let scrollView = enclosingScrollView { watch(scrollView) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func watch(_ scrollView: NSScrollView) {
        self.scrollView = scrollView
        let clip = scrollView.contentView
        offset = clip.bounds.minY
        previousOffset = offset
        clip.postsBoundsChangedNotifications = true
        observe(NSView.boundsDidChangeNotification, of: clip) { $0.boundsChanged() }
        observe(NSScrollView.didLiveScrollNotification, of: scrollView) { $0.readerMoved() }
        observe(NSScrollView.didEndLiveScrollNotification, of: scrollView) { $0.onScroll(.ended) }
        monitor(.scrollWheel) { $0.wheelTurned($1) }
        monitor(.keyDown) { view, event in
            if event.window === view.window, Self.scrollKeys.contains(Int(event.keyCode)) { view.onScroll(.key) }
        }
    }

    private func observe(_ name: Notification.Name, of object: NSView,
                         _ action: @escaping @MainActor (ReaderScrollView) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) {
            [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        })
    }

    private func monitor(_ events: NSEvent.EventTypeMask,
                         _ action: @escaping @MainActor (ReaderScrollView, NSEvent) -> Void) {
        let monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            if let self { action(self, event) }
            return event
        }
        if let monitor { monitors.append(monitor) }
    }

    private func stopWatching() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        scrollView = nil
        gestureTarget = nil
    }

    private func boundsChanged() {
        guard let scrollView else { return }
        previousOffset = offset
        offset = scrollView.contentView.bounds.minY
    }

    private func readerMoved() {
        guard let scrollView, let document = scrollView.documentView else { return }
        onScroll(.moved(by: offset - previousOffset,
                        distanceFromBottom: document.frame.height - scrollView.contentView.bounds.maxY))
    }

    private func wheelTurned(_ event: NSEvent) {
        guard let scrollView, let window = event.window, window === scrollView.window,
              let hit = target(of: event, in: window), abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
              hit.isDescendant(of: scrollView) else { return }
        let isUp = event.scrollingDeltaY > 0
        let moving = Self.scrollViewThatMoves(up: isUp, from: hit)
        guard moving === scrollView || (moving == nil && !isUp) else { return }
        let isSlight = event.hasPreciseScrollingDeltas && abs(event.scrollingDeltaY) <= ScrollFollow.bottomSlack
        onScroll(.wheel(up: isUp, isSlight: isSlight))
    }

    /// Looked up once per trackpad gesture, since it walks every row of the thread.
    private func target(of event: NSEvent, in window: NSWindow) -> NSView? {
        let isUnderWay = event.phase == .changed || event.phase == .ended || !event.momentumPhase.isEmpty
        if isUnderWay, let gestureTarget { return gestureTarget }
        guard let content = window.contentView else { return nil }
        gestureTarget = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil)
                                        ?? event.locationInWindow)
        return gestureTarget
    }

    /// A long output inside the thread scrolls first; nil when nothing can move that way.
    private static func scrollViewThatMoves(up: Bool, from view: NSView) -> NSScrollView? {
        sequence(first: view, next: \.superview).lazy.compactMap { $0 as? NSScrollView }.first { $0.canMove(up: up) }
    }
}

extension NSScrollView {
    /// False in a document that fits, also while it bounces.
    func canMove(up: Bool) -> Bool {
        let shown = contentView.bounds
        let height = documentView?.frame.height ?? 0
        guard height > shown.height - contentInsets.top - contentInsets.bottom + 1 else { return false }
        return up ? shown.minY > 1 - contentInsets.top : shown.maxY < height - 1
    }
}
