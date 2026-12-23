import SwiftUI

// See docs/notes/implementation-notes.md#main-window
public struct ActivityToolbarChip: View {
    @Binding private var isOn: Bool
    private let running: Int

    public init(isOn: Binding<Bool>, running: Int) {
        _isOn = isOn
        self.running = running
    }

    public nonisolated static func accessibilityText(running: Int) -> String {
        running > 0 ? "Activity, \(running) running" : "Activity"
    }

    public var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "sidebar.right")
                    .font(.system(size: 13))
                Text("Activity")
                if running > 0 {
                    Text(verbatim: "\(running)")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(Capsule().fill(ShuttleTheme.accent))
                }
            }
            .font(.system(size: 12.5))
            .foregroundStyle(ActivityPalette.chipText)
        }
        .buttonStyle(ActivityChipStyle(isOn: isOn))
        .help(isOn ? "Hide the Activity panel" : "Show the Activity panel")
        .accessibilityLabel(Self.accessibilityText(running: running))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

public struct SideChatToolbarChip: View {
    private let details: PanelDetails

    public init(details: PanelDetails) {
        self.details = details
    }

    public var body: some View {
        let isOn = details.current == .sideChat
        Button(action: details.toggleSideChat) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 13))
                Text("Side chat")
            }
            .font(.system(size: 12.5))
            .foregroundStyle(ActivityPalette.chipText)
        }
        .buttonStyle(ActivityChipStyle(isOn: isOn))
        .help(isOn ? "Hide the side chat" : "Ask about this conversation without adding to it")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct ActivityChipStyle: ButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        Chip(configuration: configuration, isOn: isOn)
    }

    private struct Chip: View {
        let configuration: Configuration
        let isOn: Bool
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(isOn || isHovered || configuration.isPressed ? ActivityPalette.hover : .clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .onHover { isHovered = $0 }
        }
    }
}
