import SwiftUI

struct CommandOutputView: View {
    let text: String

    var body: some View {
        Group {
            if Self.holdsTable(text) {
                MarkdownView(text)
            } else {
                Text(verbatim: text)
                    .font(.system(size: 12, design: .monospaced))
            }
        }
        .textSelection(.enabled)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ShuttleTheme.codeBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// A line opening with `|` directly above a `|---|` separator line.
    nonisolated static func holdsTable(_ text: String) -> Bool {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return zip(lines, lines.dropFirst()).contains { header, separator in
            header.hasPrefix("|") && separator.hasPrefix("|") && separator.contains("-")
                && separator.allSatisfy { "|-: ".contains($0) }
        }
    }
}
