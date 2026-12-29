import AppKit
import ShuttleCore
import SwiftUI

/// Files a tool handed over, as part of the conversation.
struct SentFilesView: View {
    enum Part: Equatable {
        case present(URL)
        case copy(SavedCopy, name: String)
        case gone(name: String)
    }

    let call: ToolCall
    let result: ToolResult
    @Environment(\.sessionFolders) private var folders

    static func parts(of result: ToolResult, in folders: [URL]) -> [Part] {
        result.outputs.compactMap { output in
            guard case .file(let path, let copy) = output else { return nil }
            if let file = LocalFile.resolve(path, in: folders) { return .present(file) }
            let name = (path as NSString).lastPathComponent
            return copy.map { .copy($0, name: name) } ?? .gone(name: name)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.parts(of: result, in: folders).enumerated()), id: \.offset) { _, part in
                view(of: part)
            }
            if call.summary != call.name {
                note(call.summary)
            }
        }
    }

    @ViewBuilder
    private func view(of part: Part) -> some View {
        switch part {
        case .present(let file):
            if LocalFile.medium(of: file) == nil {
                SentFileRow(name: file.lastPathComponent, file: file)
            } else {
                LocalMediaView(title: file.lastPathComponent, destination: file.path(percentEncoded: false))
            }
        case .copy(let copy, let name):
            LargeImage(Self.picture(copy, named: name)).id(copy.picture.id)
            if copy.isEarlier {
                note("An earlier version of \(name). The one that was sent is no longer available.")
            }
        case .gone(let name):
            SentFileRow(name: name, file: nil)
        }
    }

    private static func picture(_ copy: SavedCopy, named name: String) -> Attachment {
        let picture = copy.picture
        return Attachment(id: picture.id, kind: .image, name: name, mediaType: picture.mediaType,
                          fileURL: picture.fileURL, data: picture.data)
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: TypeSize.body))
            .foregroundStyle(ShuttleTheme.secondaryText)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SentFileRow: View {
    let name: String
    /// nil once it is gone.
    let file: URL?

    var body: some View {
        Button { if let file { LocalFile.open(file, opens: LocalFile.canOpen(file)) } } label: {
            HStack(spacing: 8) {
                if let file {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: file.path(percentEncoded: false)))
                        .resizable()
                        .frame(width: 20, height: 20)
                } else {
                    Image(systemName: "doc").frame(width: 20, height: 20)
                }
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                if file == nil {
                    Text("no longer available").foregroundStyle(ShuttleTheme.tertiaryText)
                }
            }
            .font(.system(size: TypeSize.body))
            .foregroundStyle(file == nil ? ShuttleTheme.secondaryText : .primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(ShuttleTheme.rowBackground, in: ShuttleTheme.blockShape)
            .overlay(ShuttleTheme.blockShape.strokeBorder(ShuttleTheme.hairline, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(file == nil)
        .contextMenu { if let file { FileMenu(file: file) } }
    }
}
