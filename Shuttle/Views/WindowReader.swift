import SwiftUI

/// Reports the hosting window once, when the view first lands in one.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> WindowReportingView {
        WindowReportingView(onWindow: onWindow)
    }

    func updateNSView(_ view: WindowReportingView, context: Context) {}
}

final class WindowReportingView: NSView {
    private let onWindow: (NSWindow) -> Void
    private weak var reported: NSWindow?

    init(onWindow: @escaping (NSWindow) -> Void) {
        self.onWindow = onWindow
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window !== reported else { return }
        reported = window
        onWindow(window)
    }
}
