// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/FileDiffView.swift, Apache License 2.0. Changed: renders DiffHunks with old and new line numbers in a lazy stack with a line cap, no NSTextView, no git fallback, sheet dismissal, Shuttle theme.

import ShuttleCore
import SwiftUI

struct DiffRow: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case hunk, context, added, removed }

    let id: Int
    let kind: Kind
    let oldNumber: Int?
    let newNumber: Int?
    let text: String
}

/// Hunks stay in the order given: a later edit's hunks are numbered against the file after the earlier edits.
nonisolated enum DiffRows {
    static let lineCap = 2_000

    static func build(_ hunks: [DiffHunk]) -> [DiffRow] {
        var rows: [DiffRow] = []
        rows.reserveCapacity(hunks.reduce(0) { $0 + $1.lines.count + 1 })
        for hunk in hunks {
            rows.append(DiffRow(id: rows.count, kind: .hunk, oldNumber: nil, newNumber: nil,
                                text: "@@ -\(hunk.oldStart),\(hunk.oldLines) +\(hunk.newStart),\(hunk.newLines) @@"))
            var old = hunk.oldStart
            var new = hunk.newStart
            for line in hunk.lines {
                switch line.kind {
                case .context:
                    rows.append(DiffRow(id: rows.count, kind: .context, oldNumber: old, newNumber: new,
                                        text: line.text))
                    old += 1
                    new += 1
                case .removed:
                    rows.append(DiffRow(id: rows.count, kind: .removed, oldNumber: old, newNumber: nil,
                                        text: line.text))
                    old += 1
                case .added:
                    rows.append(DiffRow(id: rows.count, kind: .added, oldNumber: nil, newNumber: new, text: line.text))
                    new += 1
                }
            }
        }
        return rows
    }
}

struct FileDiffView: View {
    let change: FileChange
    let displayPath: String

    @Environment(\.dismiss) private var dismiss
    @State private var rows: [DiffRow]?
    @State private var showsAll = false

    init(change: FileChange, displayPath: String, rows: [DiffRow]? = nil) {
        self.change = change
        self.displayPath = displayPath
        _rows = State(initialValue: rows)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .frame(minWidth: 640, idealWidth: 820, minHeight: 420, idealHeight: 620)
        .task(id: change.path) {
            guard rows == nil else { return }
            let hunks = change.hunks
            rows = await Task.detached(priority: .userInitiated) { DiffRows.build(hunks) }.value
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.text")
                .foregroundStyle(ShuttleTheme.secondaryText)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: URL(fileURLWithPath: change.path).lastPathComponent)
                    .font(.system(size: 13, weight: .semibold))
                Text(verbatim: displayPath)
                    .font(.system(size: 11.5))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if change.isNewFile {
                Text("New file")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ShuttleTheme.secondaryText)
            }
            LineCounts(added: change.added, removed: change.removed)
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var content: some View {
        if let rows {
            if rows.isEmpty {
                Text("No changes")
                    .font(.system(size: 13))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                lines(rows)
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func lines(_ rows: [DiffRow]) -> some View {
        let shown = showsAll ? rows[...] : rows.prefix(DiffRows.lineCap)
        let digits = max(String(rows.reduce(0) { max($0, $1.oldNumber ?? 0, $1.newNumber ?? 0) }).count, 2)
        let gutter = CGFloat(digits) * 7.5 + 8
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(shown) { row in
                    DiffRowView(row: row, gutter: gutter)
                }
                if shown.count < rows.count {
                    Button("\(rows.count - shown.count) more lines") { showsAll = true }
                        .buttonStyle(.link)
                        .padding(12)
                }
            }
            .padding(.vertical, 8)
        }
        .background(ShuttleTheme.codeBackground)
        .textSelection(.enabled)
    }
}

private struct DiffRowView: View {
    let row: DiffRow
    let gutter: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            number(row.oldNumber)
            number(row.newNumber)
            Text(verbatim: marker + (row.text.isEmpty ? " " : row.text))
                .foregroundStyle(row.kind == .hunk ? ShuttleTheme.tertiaryText : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 8)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, row.kind == .hunk ? 4 : 0.5)
        .background(background)
    }

    private var marker: String {
        switch row.kind {
        case .added: "+ "
        case .removed: "- "
        case .context: "  "
        case .hunk: ""
        }
    }

    private var background: Color {
        switch row.kind {
        case .added: ShuttleTheme.added.opacity(0.12)
        case .removed: ShuttleTheme.removed.opacity(0.12)
        case .context: .clear
        case .hunk: ShuttleTheme.codeHeaderBackground
        }
    }

    private func number(_ value: Int?) -> some View {
        Text(verbatim: value.map(String.init) ?? "")
            .foregroundStyle(ShuttleTheme.tertiaryText)
            .frame(width: gutter, alignment: .trailing)
    }
}

struct LineCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: "+\(added)").foregroundStyle(ShuttleTheme.added)
            Text(verbatim: "\u{2212}\(removed)").foregroundStyle(ShuttleTheme.removed)
        }
        .font(.system(size: 12, design: .monospaced))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(added) added, \(removed) removed"))
    }
}
