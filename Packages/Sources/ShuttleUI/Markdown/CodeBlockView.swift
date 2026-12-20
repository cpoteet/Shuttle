// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/MarkdownView.swift, Apache License 2.0. Changed: Shuttle theme, fixed font size, plain English, clipboard inlined.

import AppKit
import SwiftUI

struct CodeBlockView: View {
    let language: String
    let code: String
    @State private var isCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if !language.isEmpty {
                    Text(verbatim: language)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(ShuttleTheme.tertiaryText)
                }

                Spacer()

                copyButton
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(ShuttleTheme.codeHeaderBackground)

            Rectangle()
                .fill(ShuttleTheme.hairline)
                .frame(height: 0.5)

            ScrollView(.horizontal) {
                Text(SyntaxHighlighter.highlight(code, language: language))
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(ShuttleTheme.codeBackground)
        .clipShape(ShuttleTheme.cardShape)
        .overlay(
            ShuttleTheme.cardShape
                .strokeBorder(ShuttleTheme.hairline, lineWidth: 0.5)
        )
    }

    private var copyButton: some View {
        Button(action: copy) {
            HStack(spacing: 4) {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                Text(isCopied ? "Copied" : "Copy")
            }
            .font(.caption2)
            .foregroundStyle(isCopied ? ShuttleTheme.added : ShuttleTheme.tertiaryText)
        }
        .buttonStyle(.plain)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        isCopied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            isCopied = false
        }
    }
}
