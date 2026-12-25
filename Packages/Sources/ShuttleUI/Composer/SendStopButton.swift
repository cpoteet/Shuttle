import SwiftUI

/// One button in both states, so its symbols can cross-fade.
struct SendStopButton: View {
    let showsStop: Bool
    let isEnabled: Bool
    let label: String
    var help: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Image(systemName: "arrow.up")
                    .font(.symbol(13, .semibold))
                    .opacity(showsStop ? 0 : 1)
                Image(systemName: "stop.fill")
                    .font(.symbol(10))
                    .opacity(showsStop ? 1 : 0)
            }
            .animation(Motion.swap.fade(), value: showsStop)
        }
        .buttonStyle(ComposerSendButtonStyle())
        .disabled(!isEnabled)
        .help(help ?? label)
        .accessibilityLabel(label)
    }
}

private struct ComposerSendButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SendLook(configuration: configuration)
    }

    private struct SendLook: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(isEnabled ? ActivityPalette.onAccent : ActivityPalette.secondary)
                .frame(width: ComposerLook.buttonSize, height: ComposerLook.buttonSize)
                .background {
                    Circle()
                        .fill(isEnabled ? ActivityPalette.accent : ActivityPalette.track)
                        .animation(Motion.quick.fade(), value: isEnabled)
                }
                .opacity(configuration.isPressed ? 0.8 : 1)
                .contentShape(Circle())
        }
    }
}
