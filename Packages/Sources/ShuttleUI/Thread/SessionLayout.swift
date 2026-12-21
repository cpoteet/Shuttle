import SwiftUI

enum PanelPlacement: Equatable {
    case hidden, docked, overThread

    static let threadMinWidth: CGFloat = 420

    init(isShown: Bool, width: CGFloat) {
        guard isShown else {
            self = .hidden
            return
        }
        self = width >= Self.threadMinWidth + ActivityPanel.width ? .docked : .overThread
    }
}

// See docs/notes/implementation-notes.md#main-window
public struct SessionLayout<Thread: View, Composer: View, Panel: View>: View {
    private let isPanelShown: Bool
    private let thread: Thread
    private let composer: Composer
    private let panel: Panel

    public init(isPanelShown: Bool, @ViewBuilder thread: () -> Thread, @ViewBuilder composer: () -> Composer,
                @ViewBuilder panel: () -> Panel) {
        self.isPanelShown = isPanelShown
        self.thread = thread()
        self.composer = composer()
        self.panel = panel()
    }

    public var body: some View {
        GeometryReader { proxy in
            let placement = PanelPlacement(isShown: isPanelShown, width: proxy.size.width)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    thread
                        .frame(minHeight: 120)
                        .overlay(alignment: .trailing) {
                            if placement == .overThread { panelOverThread }
                        }
                    composer
                        .layoutPriority(1)
                }
                .frame(minWidth: PanelPlacement.threadMinWidth, maxWidth: .infinity, maxHeight: .infinity)
                if placement == .docked { panel }
            }
        }
    }

    private var panelOverThread: some View {
        panel.overlay(alignment: .bottom) {
            Rectangle().fill(ActivityPalette.hairline).frame(height: 1)
        }
    }
}
