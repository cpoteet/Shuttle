import ShuttleCore
import SwiftUI

struct ChangedFilesCard: View {
    let files: [FileChange]
    let folder: URL
    let agentName: String
    /// nil: no undo here at all, as in a read-only thread.
    let availability: UndoAvailability?
    let ranCommands: Bool
    /// This card's undo is being planned or sent.
    let isUndoing: Bool
    /// Any undo in the thread is in flight.
    let undoLocked: Bool
    let error: String?
    let onUndo: () -> Void
    let onOpen: (FileChange) -> Void

    /// A longer list shows its first few files until it is opened.
    static let mostFilesShownWhole = 4
    static let filesShownFolded = 3

    @State private var showsAll = false
    @Environment(\.rowToggleRelay) private var rowToggles
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ForEach(Array(shownFiles(all: showsAll).enumerated()), id: \.element.path) { index, file in
                if index > 0 { Hairline().padding(.leading, 14) }
                fileRow(file)
            }
            if files.count > Self.mostFilesShownWhole { showMoreRow }
            footnotes
        }
        .clipShape(ShuttleTheme.cardShape)
        .overlay(ShuttleTheme.cardShape.strokeBorder(ShuttleTheme.hairline, lineWidth: 0.5))
    }

    /// Deleted files come after the others, and files in a temporary folder last.
    var orderedFiles: [FileChange] {
        let isInTemporaryFolder = FilePaths.isTemporary(folder.path)
        func rank(_ file: FileChange) -> Int {
            !isInTemporaryFolder && FilePaths.isTemporary(file.path) ? 2 : file.isDeleted ? 1 : 0
        }
        return (0...2).flatMap { place in files.filter { rank($0) == place } }
    }

    func shownFiles(all: Bool) -> [FileChange] {
        all || files.count <= Self.mostFilesShownWhole ? orderedFiles
            : Array(orderedFiles.prefix(Self.filesShownFolded))
    }

    private var showMoreRow: some View {
        Button {
            rowToggles?.onToggle(!showsAll)
            withAnimation(Motion.move.move(reduceMotion: reduceMotion)) { showsAll.toggle() }
        } label: {
            Text(verbatim: showsAll ? "Show less" : "Show \(files.count - Self.filesShownFolded) more")
                .font(.system(size: TypeSize.body))
                .foregroundStyle(ShuttleTheme.secondaryText)
                .padding(.leading, 26)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Hairline().padding(.leading, 14) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(verbatim: files.count == 1 ? "1 file changed" : "\(files.count) files changed")
                .font(.heading(TypeSize.body))
                .foregroundStyle(ActivityPalette.text)
            if files.contains(where: { $0.lineCount != .unknown }) {
                LineCounts(added: files.reduce(0) { $0 + $1.added }, removed: files.reduce(0) { $0 + $1.removed })
            }
            Spacer()
            undoControl
        }
        .frame(minHeight: 26)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .background(ShuttleTheme.rowBackground)
        .overlay(alignment: .bottom) { Hairline() }
    }

    @ViewBuilder
    private var undoControl: some View {
        if offersUndo {
            HStack(spacing: 6) {
                if isUndoing { ProgressView().controlSize(.mini) }
                Button("Undo", action: onUndo)
                    .controlSize(.small)
                    .disabled(availability == .running || undoLocked)
                    .help(availability == .running ? "Wait for the current reply to finish, then undo." : "")
            }
        } else if availability == .undone {
            Text("Undone")
                .font(.system(size: TypeSize.detail))
                .foregroundStyle(ShuttleTheme.secondaryText)
        }
    }

    private func fileRow(_ file: FileChange) -> some View {
        Button {
            onOpen(file)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: file.isFromCommand ? "terminal" : "doc")
                    .font(.symbol(12))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                    .frame(width: 16)
                    .accessibilityLabel(file.isFromCommand ? "Changed by a command" : "")
                    .accessibilityHidden(!file.isFromCommand)
                Text(verbatim: URL(fileURLWithPath: file.path).lastPathComponent)
                    .font(.system(size: TypeSize.body))
                    .lineLimit(1)
                    .layoutPriority(1)
                let parent = FilePaths.parent(of: file.path, in: folder)
                if !parent.isEmpty {
                    Text(verbatim: parent)
                        .font(.system(size: TypeSize.small))
                        .foregroundStyle(ShuttleTheme.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 8)
                if file.isDeleted {
                    Text("Deleted")
                        .font(.system(size: TypeSize.small))
                        .foregroundStyle(ShuttleTheme.secondaryText)
                }
                if file.lineCount != .unknown { LineCounts(added: file.added, removed: file.removed) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(FilePaths.display(file.path, in: folder))
    }

    @ViewBuilder
    private var footnotes: some View {
        let lines = footnoteLines
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.text) { line in
                    Text(verbatim: line.text)
                        .foregroundStyle(line.isError ? ShuttleTheme.error : ShuttleTheme.secondaryText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.system(size: TypeSize.small))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .overlay(alignment: .top) { Hairline() }
        }
    }

    var offersUndo: Bool {
        switch availability {
        case .available, .availableFromEarlierReply, .running: true
        case .undone, .noUndoPoint, .unsupported, .onlyCommands, nil: false
        }
    }

    var footnoteLines: [(text: String, isError: Bool)] {
        var lines: [(text: String, isError: Bool)] = []
        switch availability {
        case .availableFromEarlierReply:
            lines.append(("\(agentName) started this reply, so Undo also restores files the reply before it changed.",
                          false))
        case .noUndoPoint:
            lines.append(("\(agentName) started this reply before any message of yours, so it can't be undone.", false))
        default:
            break
        }
        if let commandLine { lines.append((commandLine, false)) }
        if let error { lines.append((error, true)) }
        return lines
    }

    private var commandLine: String? {
        switch availability {
        case nil, .unsupported: nil
        case .onlyCommands: "Commands made these changes, so they can't be undone here."
        default:
            if files.contains(where: \.isFromCommand) {
                "Undo doesn't restore files changed by commands (terminal icon)."
            } else {
                ranCommands ? "Changes made by commands to other files aren't undone." : nil
            }
        }
    }
}

nonisolated enum FilePaths {
    /// The path relative to `folder`, or with `~` for the home folder when outside it.
    static func display(_ path: String, in folder: URL) -> String {
        let root = folder.standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        if path.hasPrefix(prefix) { return String(path.dropFirst(prefix.count)) }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    static func isTemporary(_ path: String) -> Bool {
        ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"].contains { path.hasPrefix($0) }
    }

    static func abbreviated(_ file: URL) -> String {
        (file.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }

    /// The containing folder as `display` shows it; empty for a file directly in `folder`.
    static func parent(of path: String, in folder: URL) -> String {
        let shown = display(path, in: folder)
        guard let slash = shown.lastIndex(of: "/") else { return "" }
        return String(shown[..<slash])
    }
}
