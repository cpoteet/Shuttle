import AppKit
import SwiftUI

// See docs/notes/implementation-notes.md#title
/// Keeps the window's own colors behind the title in full screen, where macOS puts the toolbar in a window of its own.
@MainActor public final class FullScreenTitle {
    private(set) var panelWidth: CGFloat = 0
    private var panel: UUID?

    private weak var window: NSWindow?
    private var observers: [any NSObjectProtocol] = []
    private var isLeaving = false
    private let hidden = NSHashTable<NSView>.weakObjects()
    private let backdrop = TitleBackdrop()

    public init() {}

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    public func install(in window: NSWindow) {
        observers.forEach(NotificationCenter.default.removeObserver)
        self.window = window
        isLeaving = false
        observers = [
            // The toolbar's window too: macOS makes new backgrounds, such as for a sidebar that comes back.
            observe(NSWindow.didUpdateNotification, of: nil) { $0.update() },
            observe(NSWindow.willExitFullScreenNotification, of: window) {
                $0.isLeaving = true
                $0.uncover()
            },
            observe(NSWindow.didExitFullScreenNotification, of: window) { $0.isLeaving = false },
        ]
    }

    /// `nil` once the panel is gone; by then another may have taken its place.
    func panel(_ id: UUID, is width: CGFloat?) {
        guard width != nil || id == panel else { return }
        panel = width == nil ? nil : id
        panelWidth = width ?? 0
    }

    private func observe(_ name: Notification.Name, of window: NSWindow?,
                         _ action: @escaping @MainActor (FullScreenTitle) -> Void) -> any NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
    }

    private func update() {
        guard !isLeaving, let window, window.styleMask.contains(.fullScreen),
              let bar = window.standardWindowButton(.closeButton)?.superview, let barWindow = bar.window,
              barWindow !== window else { return }
        cover(behind: bar, isLowered: barWindow.frame.maxY < window.frame.maxY - 0.5,
              isActive: NSApp.isActive && window.isMainWindow)
    }

    // MARK: - The title bar

    /// Lets the window show through, or draws its columns once the menu bar has pushed the bar down over the content.
    func cover(behind bar: NSView, isLowered: Bool, isActive: Bool) {
        guard let container = bar.superview else { return }
        let backgrounds = container.subviews.prefix { $0 !== bar }.filter { $0 !== backdrop }
        for background in backgrounds where !background.isHidden {
            background.isHidden = true
            hidden.add(background)
        }
        if backdrop.superview !== container {
            backdrop.frame = container.bounds
            backdrop.autoresizingMask = [.width, .height]
            container.addSubview(backdrop, positioned: .below, relativeTo: bar)
        }
        let sidebar = backgrounds.first { $0.frame.minX <= 0 && $0.frame.width < container.bounds.width }
        backdrop.columns = .init(sidebar: sidebar?.frame.maxX ?? 0, panel: panelWidth, isActive: isActive)
        backdrop.isHidden = !isLowered
    }

    func uncover() {
        for background in hidden.allObjects { background.isHidden = false }
        hidden.removeAllObjects()
        backdrop.removeFromSuperview()
    }
}

final class TitleBackdrop: NSView {
    struct Columns: Equatable {
        var sidebar: CGFloat = 0
        var panel: CGFloat = 0
        var isActive = true
    }

    var columns = Columns() {
        didSet { if columns != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(ActivityPalette.window).setFill()
        bounds.fill()
        NSColor(columns.isActive ? ActivityPalette.panel : ActivityPalette.panelInactive).setFill()
        NSRect(x: 0, y: 0, width: columns.sidebar, height: bounds.height).fill()
        guard columns.panel > 0 else { return }
        let panel = NSRect(x: bounds.maxX - columns.panel, y: 0, width: columns.panel, height: bounds.height)
        panel.fill()
        NSColor(ActivityPalette.hairline).setFill()
        NSRect(x: panel.minX, y: 0, width: 1, height: bounds.height).fill()
    }
}

extension EnvironmentValues {
    @Entry public var fullScreenTitle: FullScreenTitle?
}
