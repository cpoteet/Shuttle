import SwiftUI

public enum PanelContent: Equatable, Sendable { case none, activity, detail }

enum PanelWidth {
    static let activity: CGFloat = 312

    static func detail(available: CGFloat) -> CGFloat {
        min(max((available / 2).rounded(.down), 420), 720)
    }

    static func of(_ content: PanelContent, available: CGFloat) -> CGFloat {
        switch content {
        case .none: 0
        case .activity: activity
        case .detail: detail(available: available)
        }
    }
}

enum PanelPlacement: Equatable {
    case hidden, docked, overThread

    static let threadMinWidth: CGFloat = 420

    init(content: PanelContent, available: CGFloat) {
        guard content != .none else {
            self = .hidden
            return
        }
        let panel = PanelWidth.of(content, available: available)
        self = available >= Self.threadMinWidth + panel ? .docked : .overThread
    }
}

// See docs/notes/implementation-notes.md#main-window
public struct SessionLayout<Thread: View, Composer: View, Panel: View>: View {
    private let content: PanelContent
    private let thread: Thread
    private let composer: Composer
    private let panel: Panel

    public init(content: PanelContent, @ViewBuilder thread: () -> Thread, @ViewBuilder composer: () -> Composer,
                @ViewBuilder panel: () -> Panel) {
        self.content = content
        self.thread = thread()
        self.composer = composer()
        self.panel = panel()
    }

    public var body: some View {
        GeometryReader { proxy in
            let placement = PanelPlacement(content: content, available: proxy.size.width)
            let width = PanelWidth.of(content, available: proxy.size.width)
            VStack(spacing: 0) {
                PlainBox(fills: true) { thread }
                    .environment(\.widthUnderPanel, placement == .overThread ? width : 0)
                    .frame(minHeight: 120)
                    .anchorPreference(key: ThreadBounds.self, value: .bounds) { $0 }
                composer
                    .layoutPriority(1)
            }
            .frame(minWidth: PanelPlacement.threadMinWidth, maxWidth: .infinity, maxHeight: .infinity)
            .coordinateSpace(.named(ComposerLook.sessionSpace))
            .padding(.trailing, placement == .docked ? width : 0)
            .overlayPreferenceValue(ThreadBounds.self, alignment: .topTrailing) { thread in
                // One place for both placements, so a resize doesn't rebuild an open detail.
                if placement != .hidden {
                    GeometryReader { proxy in
                        let height = placement == .docked ? proxy.size.height : thread.map { proxy[$0].height }
                        panel
                            .frame(width: width, height: height)
                            .overlay(alignment: .bottom) {
                                if placement == .overThread {
                                    Rectangle().fill(ActivityPalette.hairline).frame(height: 1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
        }
    }
}

extension EnvironmentValues {
    /// How much of the thread's trailing side the panel covers.
    @Entry var widthUnderPanel: CGFloat = 0
}

private struct ThreadBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}
