import ShuttleCore
import SwiftUI

/// An edit's changes as the rows a card draws, file by file.
nonisolated struct ProposedChangeRows: Identifiable, Equatable {
    struct Row: Identifiable, Equatable {
        enum Kind: Equatable { case context, added, removed, gap }

        let id: String
        let kind: Kind
        let text: String
    }

    let id: Int
    let path: String
    let label: String?
    let removesFile: Bool
    let added: Int
    let removed: Int
    let rows: [Row]

    static func files(_ changes: [ProposedChange], in folder: URL?) -> [ProposedChangeRows] {
        changes.enumerated().map { index, change in
            ProposedChangeRows(id: index, path: shown(change.path, in: folder), label: label(change, in: folder),
                               removesFile: change.effect == .delete, added: change.added, removed: change.removed,
                               rows: rows(change.places, file: index))
        }
    }

    static func scrollHint(_ files: [ProposedChangeRows]) -> String {
        let lines = files.reduce(0) { total, file in total + file.rows.count { $0.kind != .gap } }
        let count = lines == 1 ? "1 line" : "\(lines) lines"
        return (files.count > 1 ? "\(files.count) files, \(count)" : count) + ". Scroll to read them all."
    }

    private static func shown(_ path: String, in folder: URL?) -> String {
        folder.map { FilePaths.display(path, in: $0) } ?? (path as NSString).abbreviatingWithTildeInPath
    }

    private static func label(_ change: ProposedChange, in folder: URL?) -> String? {
        let effect: String? = switch change.effect {
        case .edit: nil
        case .create: change.places.isEmpty ? "New empty file" : "New file"
        case .overwrite: change.places.isEmpty ? "Empties the file" : "Writes the whole file"
        case .delete: "Deletes file"
        case .move(let target): "Moves to \(shown(target, in: folder))"
        }
        let parts = [effect, change.note].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func rows(_ places: [[DiffLine]], file: Int) -> [Row] {
        var rows: [Row] = []
        func add(_ kind: Row.Kind, _ text: String) {
            rows.append(Row(id: "\(file)-\(rows.count)", kind: kind, text: text))
        }
        for (index, lines) in places.enumerated() {
            if index > 0 { add(.gap, "⋯") }
            for line in lines {
                switch line.kind {
                case .context: add(.context, line.text)
                case .added: add(.added, line.text)
                case .removed: add(.removed, line.text)
                }
            }
        }
        return rows
    }
}

struct ProposedChangesView: View {
    let files: [ProposedChangeRows]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
            ForEach(files) { file in
                Section {
                    ForEach(file.rows) { ProposedChangeRow(row: $0) }
                } header: {
                    header(file)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func header(_ file: ProposedChangeRows) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: file.path)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let label = file.label {
                Text(verbatim: label)
                    .font(ApprovalLook.hintFont)
                    .foregroundStyle(file.removesFile ? ShuttleTheme.removed : ShuttleTheme.secondaryText)
            }
            HStack(spacing: 6) {
                if file.added > 0 { Text(verbatim: "+\(file.added)").foregroundStyle(ShuttleTheme.added) }
                if file.removed > 0 { Text(verbatim: "\u{2212}\(file.removed)").foregroundStyle(ShuttleTheme.removed) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("\(file.added) added, \(file.removed) removed"))
        }
        .font(ApprovalLook.codeFont)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(ShuttleTheme.codeHeaderBackground)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct ProposedChangeRow: View {
    let row: ProposedChangeRows.Row

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: marker).frame(width: 16, alignment: .leading)
            Text(verbatim: row.text.isEmpty ? " " : row.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(ApprovalLook.codeFont)
        .foregroundStyle(row.kind == .gap ? ShuttleTheme.tertiaryText : Color.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 1)
        .background(background)
    }

    private var marker: String {
        switch row.kind {
        case .added: "+"
        case .removed: "-"
        case .context, .gap: " "
        }
    }

    private var background: Color {
        switch row.kind {
        case .added: ShuttleTheme.added.opacity(0.12)
        case .removed: ShuttleTheme.removed.opacity(0.12)
        case .context, .gap: .clear
        }
    }
}
