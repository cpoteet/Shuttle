import AppKit
import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#outputs
struct OutputsSection: View {
    let model: SessionModel

    @AppStorage("activity.outputs.collapsed") private var isCollapsed = false
    @State private var collector = OutputsCollector()
    @State private var showsAllFiles = false
    @State private var showsAllLinks = false
    @State private var shownImage: Attachment?
    @Environment(\.sessionFolders) private var folders
    @Environment(\.pictureFinder) private var pictures
    @Environment(\.openURL) private var openURL

    static let fewFiles = 6
    static let fewLinks = 4

    var body: some View {
        let outputs = collector.collect(model.items, folders: folders, pictures: pictures,
                                        isRunning: model.isTurnRunning)
        if outputs != Outputs() {
            VStack(alignment: .leading, spacing: 8) {
                ActivitySectionHeader(title: "Outputs", isCollapsed: $isCollapsed)
                if !isCollapsed {
                    list(outputs.files, few: Self.fewFiles, showsAll: $showsAllFiles)
                    if !outputs.links.isEmpty {
                        ActivityGroupLabel(text: "Links · \(outputs.links.count)")
                            .padding(.top, outputs.files.isEmpty ? 0 : 8)
                        list(outputs.links, few: Self.fewLinks, showsAll: $showsAllLinks)
                    }
                }
            }
            .sheet(item: $shownImage) { image in
                ImageViewer(attachment: ThreadAttachment(image),
                            source: ImageSource(fileURL: image.fileURL, data: image.data),
                            size: CGSize(width: 760, height: 560))
            }
            ActivitySectionDivider()
        }
    }

    private func list(_ items: [OutputItem], few: Int, showsAll: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Self.shown(items, few: few, showsAll: showsAll.wrappedValue)) { item in
                OutputRow(item: item, place: Self.place(of: item, among: items)) { open(item) }
            }
            if items.count > few + 1 {
                Button(showsAll.wrappedValue ? "Show fewer" : "Show all \(items.count)") {
                    showsAll.wrappedValue.toggle()
                }
                .buttonStyle(ActivityLinkButtonStyle())
                .padding(.horizontal, 6)
                .padding(.top, 4)
            }
        }
    }

    /// What is off about it, else the folder of a file whose name another has too.
    nonisolated static func place(of item: OutputItem, among items: [OutputItem]) -> String? {
        if item.isGone { return "no longer available" }
        if item.isEarlier { return "earlier version" }
        guard item.url.isFileURL, items.count(where: { $0.title == item.title }) > 1 else { return nil }
        return (item.original ?? item.url).deletingLastPathComponent().lastPathComponent
    }

    /// One more than a few shows as itself: a button would take the same line.
    nonisolated static func shown(_ items: [OutputItem], few: Int, showsAll: Bool) -> [OutputItem] {
        showsAll || items.count <= few + 1 ? items : Array(items.prefix(few))
    }

    private func open(_ item: OutputItem) {
        if item.url.isFileURL, LocalFile.medium(of: item.url) == .image,
           let image = ResultImage.onDisk(item.url.path(percentEncoded: false), name: item.title) {
            shownImage = image
        } else {
            openURL(item.url)
        }
    }
}

private struct OutputRow: View {
    let item: OutputItem
    let place: String?
    let onOpen: () -> Void
    @State private var isHovered = false
    @State private var thumbnail: DecodedImage?

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 9) {
                icon.frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: item.title)
                        .font(.system(size: TypeSize.body))
                        .foregroundStyle(ActivityPalette.text)
                        .lineLimit(item.hasTitle ? 2 : 1)
                        .truncationMode(item.hasTitle ? .tail : .middle)
                    if let detail = item.detail {
                        Text(verbatim: detail)
                            .font(.system(size: TypeSize.small))
                            .foregroundStyle(ActivityPalette.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                .layoutPriority(1)
                if let place {
                    Text(verbatim: place)
                        .font(.system(size: TypeSize.small))
                        .foregroundStyle(ActivityPalette.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .hoverFill(isHovered ? ActivityPalette.hover : .clear, in: Corner.shape(Corner.row), isHovered: isHovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.isGone)
        .opacity(item.isGone ? 0.55 : 1)
        .onHover { isHovered = $0 && !item.isGone }
        .help(Self.help(for: item))
        .contextMenu {
            if item.isGone {
                EmptyView()
            } else if item.url.isFileURL {
                FileMenu(file: item.url)
            } else {
                Button("Open in Browser", action: onOpen)
                Button("Copy Link") { UserMessageView.copy(item.url.absoluteString) }
            }
        }
        .task(id: item.url) { await loadThumbnail() }
    }

    @ViewBuilder
    private var icon: some View {
        if let thumbnail {
            Image(decorative: thumbnail.cgImage, scale: 2)
                .resizable()
                .scaledToFill()
                .frame(width: 24, height: 24)
                .clipShape(Corner.shape(Corner.small))
        } else if item.isGone {
            Image(systemName: "doc")
                .font(.symbol(14))
                .foregroundStyle(ActivityPalette.secondary)
        } else if item.url.isFileURL {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path(percentEncoded: false)))
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "globe")
                .font(.symbol(14))
                .foregroundStyle(ActivityPalette.secondary)
        }
    }

    private static func help(for item: OutputItem) -> String {
        if item.url.isFileURL { return FilePaths.abbreviated(item.original ?? item.url) }
        return [item.hint, item.url.absoluteString].compactMap(\.self).joined(separator: "\n")
    }

    private func loadThumbnail() async {
        guard item.url.isFileURL, LocalFile.medium(of: item.url) == .image,
              let image = ResultImage.onDisk(item.url.path(percentEncoded: false), name: item.title) else { return }
        thumbnail = await ThumbnailCache.shared.thumbnail(for: image.id, from: ImageSource(fileURL: item.url, data: nil),
                                                          maxPixelSize: Int(AttachmentThumbnails.size * 2))
    }
}
