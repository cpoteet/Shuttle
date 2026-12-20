import ImageIO
import ShuttleCore
import SwiftUI

struct AttachmentStrip: View {
    let attachments: [Attachment]
    let pendingCount: Int
    let onRemove: (UUID) -> Void

    static let height: CGFloat = 48

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    AttachmentStripItem(attachment: attachment) { onRemove(attachment.id) }
                }
                if pendingCount > 0 {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: Self.height, height: Self.height)
                        .background(ShuttleTheme.rowBackground, in: AttachmentStripItem.shape)
                        .accessibilityLabel("Adding attachment")
                }
            }
            .padding(.top, 6)
            .padding(.trailing, 6)
        }
        .frame(height: Self.height + 6)
    }
}

private struct AttachmentStripItem: View {
    let attachment: Attachment
    let onRemove: () -> Void
    @State private var isHovered = false
    @State private var thumbnail: Thumbnail?

    static let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

    var body: some View {
        content
            .frame(height: AttachmentStrip.height)
            .clipShape(Self.shape)
            .overlay(Self.shape.strokeBorder(ShuttleTheme.hairline, lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                if isHovered {
                    Button(action: onRemove) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.65))
                    }
                    .buttonStyle(.plain)
                    .offset(x: 6, y: -6)
                    .help("Remove")
                }
            }
            .onHover { isHovered = $0 }
            .help(attachment.name)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(attachment.name)
            .accessibilityAction(named: "Remove", onRemove)
    }

    @ViewBuilder private var content: some View {
        if attachment.kind == .image {
            Group {
                if let thumbnail {
                    Image(decorative: thumbnail.image, scale: 2)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ShuttleTheme.rowBackground
                        .overlay(Image(systemName: "photo").foregroundStyle(ShuttleTheme.tertiaryText))
                }
            }
            .frame(width: AttachmentStrip.height)
            .task(id: attachment.id) { thumbnail = await Thumbnail.load(attachment) }
        } else {
            HStack(spacing: 8) {
                Image(systemName: attachment.kind == .document ? "doc.richtext" : "doc")
                    .font(.system(size: 18))
                    .foregroundStyle(ShuttleTheme.secondaryText)
                VStack(alignment: .leading, spacing: 1) {
                    Text(attachment.name)
                        .font(.system(size: 12.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(kindName)
                        .font(.system(size: 11))
                        .foregroundStyle(ShuttleTheme.secondaryText)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: 200, alignment: .leading)
            .frame(maxHeight: .infinity)
            .background(ShuttleTheme.rowBackground)
        }
    }

    private var kindName: String {
        guard attachment.kind == .file else { return "PDF" }
        let pathExtension = (attachment.name as NSString).pathExtension
        return pathExtension.isEmpty ? "File" : pathExtension.uppercased()
    }
}

private struct Thumbnail: @unchecked Sendable {
    let image: CGImage

    static func load(_ attachment: Attachment) async -> Thumbnail? {
        let url = attachment.fileURL
        let data = attachment.data
        let maxPixelSize = Int(AttachmentStrip.height * 2)
        return await Task.detached {
            let source = url.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
                ?? data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
            guard let source else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(Thumbnail.init)
        }.value
    }
}
