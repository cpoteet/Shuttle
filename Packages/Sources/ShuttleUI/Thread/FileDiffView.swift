// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcChatKit/FileDiffView.swift, Apache License 2.0. Changed: renders DiffHunks with old and new line numbers in a lazy stack with a line cap, no NSTextView, no git fallback, no header or sheet, Shuttle theme.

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

    @State private var rows: [DiffRow]?
    @State private var showsAll = false

    init(change: FileChange, rows: [DiffRow]? = nil) {
        self.change = change
        _rows = State(initialValue: rows)
    }

    var body: some View {
        content
            .task {
                guard rows == nil else { return }
                let hunks = change.hunks
                rows = await Task.detached(priority: .userInitiated) { DiffRows.build(hunks) }.value
            }
    }

    @ViewBuilder
    private var content: some View {
        if let rows {
            if rows.isEmpty {
                Text(change.lineCount == .inHunks ? "No changes" : "No preview of this change")
                    .font(.system(size: TypeSize.body))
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
                        .buttonStyle(ActivityLinkButtonStyle())
                        .padding(12)
                }
            }
            .padding(.vertical, 8)
        }
        .background(ShuttleTheme.codeBackground)
        .textSelection(.enabled)
    }
}

struct DiffRowView: View {
    let row: DiffRow
    let gutter: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            number(row.oldNumber)
            number(row.newNumber)
            Text(verbatim: marker + (row.text.isEmpty ? " " : row.text))
                .foregroundStyle(row.kind == .hunk ? ShuttleTheme.tertiaryText : ActivityPalette.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 8)
                .padding(.trailing, 12)
        }
        .font(.system(size: TypeSize.code, design: .monospaced))
        .padding(.vertical, 0.5)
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
        Text(verbatim: value.map(String.init) ?? " ")
            .foregroundStyle(ShuttleTheme.tertiaryText)
            .frame(width: gutter, alignment: .trailing)
    }
}

struct LineCounts: View {
    let added: Int
    let removed: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: "+\(added.formatted())").foregroundStyle(ShuttleTheme.added)
            Text(verbatim: "\u{2212}\(removed.formatted())").foregroundStyle(ShuttleTheme.removed)
        }
        .font(.system(size: TypeSize.code, design: .monospaced))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(added.formatted()) added, \(removed.formatted()) removed"))
    }
}
