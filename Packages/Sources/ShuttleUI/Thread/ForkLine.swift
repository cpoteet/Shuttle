import SwiftUI

/// Where a fork's copied part ends.
struct ForkLine: View {
    let title: String
    let onOpen: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.branch")
                .font(.symbol(11))
                .accessibilityHidden(true)
            Text("Forked from")
                .accessibilityHidden(true)
            Button(action: onOpen) {
                Text(verbatim: title)
                    .underline(isHovered)
                    .foregroundStyle(ShuttleTheme.text)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { isHovered = $0 }
            .help("Open the original")
            .accessibilityLabel(Text(verbatim: "Forked from \(title). Open the original."))
        }
        .font(.system(size: TypeSize.detail))
        .foregroundStyle(ShuttleTheme.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
    }
}
