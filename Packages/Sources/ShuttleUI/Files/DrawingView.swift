import ShuttleCore
import SwiftUI

/// A drawing the agent made, which the browser shows.
struct DrawingView: View {
    let title: String
    let code: String

    @State private var showsCode: Bool
    @State private var failed = false
    @Environment(\.rowToggleRelay) private var rowToggles
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(title: String, code: String, showsCode: Bool = false) {
        self.title = title
        self.code = code
        _showsCode = State(initialValue: showsCode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: ToolRowView.symbol(for: .drawing))
                    .font(.symbol(15))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .frame(width: 20, height: 20)
                Text(verbatim: title)
                    .font(.system(size: TypeSize.body, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                Button("Open in Browser") {
                    Task { failed = await !DrawingPage.open(title: title, code: code) }
                }
                Button {
                    rowToggles?.onToggle(!showsCode)
                    withAnimation(Motion.move.move(reduceMotion: reduceMotion)) { showsCode.toggle() }
                } label: {
                    Image(systemName: showsCode ? "chevron.up" : "chevron.down")
                        .font(.symbol(9, .semibold))
                        .foregroundStyle(ShuttleTheme.tertiaryText)
                        .frame(width: 20, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(showsCode ? "Hide the code" : "Show the code")
                .accessibilityLabel(Text(showsCode ? "Hide the code" : "Show the code"))
            }
            if failed {
                Text("The drawing couldn’t be opened in a browser.")
                    .font(.system(size: TypeSize.small))
                    .foregroundStyle(ShuttleTheme.error)
            }
            if showsCode {
                CappedScrollText(text: code, color: .primary)
                    .padding(8)
                    .background(ShuttleTheme.codeBackground, in: Corner.shape(Corner.row))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(ShuttleTheme.rowBackground, in: ShuttleTheme.blockShape)
        .overlay(ShuttleTheme.blockShape.strokeBorder(ShuttleTheme.hairline, lineWidth: 0.5))
    }
}
