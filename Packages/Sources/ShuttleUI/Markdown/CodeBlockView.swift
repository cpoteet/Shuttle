// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/MarkdownView.swift, Apache License 2.0. Changed: Shuttle theme, fixed font size, plain English, clipboard inlined, Run for commands, a single line wraps.

import AppKit
import ShuttleCore
import SwiftUI

struct CodeBlockView: View {
    let language: String
    let code: String
    var isClosed = true
    @State private var copyMark = CopyMark()
    @Environment(\.commandRunner) private var runner

    /// A longer line, such as encoded data, scrolls.
    private static let longestWrapped = 2_000

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if !language.isEmpty {
                    Text(verbatim: language)
                        .font(.system(size: TypeSize.small, weight: .medium, design: .monospaced))
                        .foregroundStyle(ShuttleTheme.tertiaryText)
                }

                Spacer()

                if let runner, isWrapped, let command = AgentCommand.text(language: language, code: code) {
                    CommandButtons(command: command, runner: runner)
                }
                copyButton
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(ShuttleTheme.codeHeaderBackground)

            Rectangle()
                .fill(ShuttleTheme.hairline)
                .frame(height: 0.5)

            if isWrapped {
                codeText
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            } else {
                ScrollView(.horizontal) {
                    codeText
                        .fixedSize()
                        .padding(12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(ShuttleTheme.codeBackground)
        .clipShape(ShuttleTheme.blockShape)
        .overlay(
            ShuttleTheme.blockShape
                .strokeBorder(ShuttleTheme.hairline, lineWidth: 0.5)
        )
    }

    // See docs/notes/implementation-notes.md#commands-from-a-reply
    private var isWrapped: Bool {
        isClosed && code.utf8.count <= Self.longestWrapped && !code.contains(where: \.isNewline)
    }

    private var codeText: some View {
        Text(SyntaxHighlighter.highlight(code, language: language))
            .textSelection(.enabled)
    }

    private var copyButton: some View {
        CodeHeaderButton(title: copyMark.isShown ? "Copied" : "Copy", symbol: copyMark.isShown ? "checkmark" : "doc.on.doc",
                         color: copyMark.isShown ? ShuttleTheme.added : ShuttleTheme.tertiaryText, action: copy)
            .hidesCopyMark($copyMark)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        copyMark.show()
    }
}

/// Apart from the block, so a run redraws only its buttons.
private struct CommandButtons: View {
    let command: String
    let runner: CommandRunner

    var body: some View {
        let run = runner.latest(command)
        HStack(spacing: 12) {
            if let run, run.isRunning {
                CodeHeaderButton(title: "Running", symbol: "circle.dotted", color: ShuttleTheme.added) {
                    runner.show(run)
                }
                .help("Show the output")
            } else {
                if let run {
                    CodeHeaderButton(title: "Output", symbol: "text.alignleft") { runner.show(run) }
                        .help("Show the output of the last run")
                }
                CodeHeaderButton(title: "Run", symbol: "play") { runner.run(command) }
                    .help("Run this command and show its output")
            }
        }
        .padding(.trailing, 4)
    }
}

private struct CodeHeaderButton: View {
    let title: String
    let symbol: String
    var color = ShuttleTheme.tertiaryText
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                Text(verbatim: title)
            }
            .font(.system(size: TypeSize.small))
            .foregroundStyle(color)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
