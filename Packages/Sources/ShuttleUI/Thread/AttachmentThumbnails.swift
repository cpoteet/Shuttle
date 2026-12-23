import AppKit
import ImageIO
import ShuttleCore
import SwiftUI

struct AttachmentThumbnails: View {
    let attachments: [ThreadAttachment]
    var alignment = HorizontalAlignment.leading
    /// Reads an image's bytes from the model, only when no thumbnail is cached.
    let bytes: (ThreadAttachment) -> Data?
    let onOpen: (ThreadAttachment) -> Void

    static let size: CGFloat = 96
    static let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    var body: some View {
        WrappingRow(spacing: 8, maxItemWidth: 240, alignment: alignment) {
            ForEach(attachments) { attachment in
                if attachment.kind == .image {
                    ImageThumbnail(attachment: attachment, bytes: { bytes(attachment) }) { onOpen(attachment) }
                } else {
                    FileChip(attachment: attachment)
                }
            }
        }
    }
}

private struct ImageThumbnail: View {
    let attachment: ThreadAttachment
    let bytes: () -> Data?
    let onOpen: () -> Void
    @State private var image: DecodedImage?

    init(attachment: ThreadAttachment, bytes: @escaping () -> Data?, onOpen: @escaping () -> Void) {
        self.attachment = attachment
        self.bytes = bytes
        self.onOpen = onOpen
        _image = State(initialValue: ThumbnailCache.shared.cached(attachment.id))
    }

    var body: some View {
        Button(action: onOpen) {
            ShuttleTheme.rowBackground
                .overlay {
                    if let image {
                        Image(decorative: image.cgImage, scale: 2)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Image(systemName: "photo").foregroundStyle(ShuttleTheme.tertiaryText)
                    }
                }
                .frame(width: AttachmentThumbnails.size, height: AttachmentThumbnails.size)
                .clipShape(AttachmentThumbnails.shape)
                .overlay(AttachmentThumbnails.shape.strokeBorder(ShuttleTheme.hairline, lineWidth: 1))
                .contentShape(AttachmentThumbnails.shape)
        }
        .buttonStyle(.plain)
        .help(attachment.name)
        .accessibilityLabel(attachment.name)
        .accessibilityHint("Opens the image")
        .task(id: attachment.id) {
            guard image == nil else { return }
            let source = ImageSource(attachment, bytes: bytes)
            image = await ThumbnailCache.shared.thumbnail(for: attachment.id, from: source,
                                                          maxPixelSize: Int(AttachmentThumbnails.size * 2))
        }
    }
}

private struct FileChip: View {
    let attachment: ThreadAttachment

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: attachment.kind == .document ? "doc.richtext" : "doc")
                .font(.system(size: 18))
                .foregroundStyle(ShuttleTheme.secondaryText)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: attachment.name)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: kindName)
                    .font(.system(size: 11))
                    .foregroundStyle(ShuttleTheme.secondaryText)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 44)
        .background(ShuttleTheme.rowBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(ShuttleTheme.hairline, lineWidth: 1))
        .help(attachment.fileURL?.path(percentEncoded: false) ?? attachment.name)
        .accessibilityElement(children: .combine)
    }

    private var kindName: String {
        if attachment.kind == .document { return "PDF" }
        let pathExtension = (attachment.name as NSString).pathExtension
        return pathExtension.isEmpty ? "File" : pathExtension.uppercased()
    }
}

// MARK: - Decoding

nonisolated struct DecodedImage: @unchecked Sendable {
    let cgImage: CGImage
}

/// Where an image's bytes are: the bytes the message carries (what was sent), else its file while it exists.
nonisolated struct ImageSource: Sendable {
    let fileURL: URL?
    let data: Data?

    @MainActor
    init(_ attachment: ThreadAttachment, bytes: () -> Data?) {
        if let sent = bytes() {
            fileURL = nil
            data = sent
        } else if let url = attachment.fileURL,
                  FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            fileURL = url
            data = nil
        } else {
            fileURL = nil
            data = nil
        }
    }

    init(fileURL: URL?, data: Data?) {
        self.fileURL = fileURL
        self.data = data
    }

    /// Oriented; read from the header, without decoding.
    func pixelSize() -> CGSize? {
        guard let imageSource, let values = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
              let width = values[kCGImagePropertyPixelWidth] as? CGFloat, width > 0,
              let height = values[kCGImagePropertyPixelHeight] as? CGFloat, height > 0 else { return nil }
        let isOnItsSide = (values[kCGImagePropertyOrientation] as? Int ?? 1) > 4
        return isOnItsSide ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// Oriented, with its longest edge at most `maxPixelSize`.
    func decode(maxPixelSize: Int) -> DecodedImage? {
        guard let imageSource else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary).map(DecodedImage.init)
    }

    private var imageSource: CGImageSource? {
        fileURL.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
            ?? data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
    }
}

/// Thumbnails by attachment id, decoded off the main actor once and kept while memory allows.
nonisolated final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()
    static let large = ThumbnailCache(limit: 20)

    private final class Entry {
        let image: DecodedImage
        init(_ image: DecodedImage) { self.image = image }
    }

    private let cache = NSCache<NSUUID, Entry>()

    init(limit: Int = 300) {
        cache.countLimit = limit
    }

    func cached(_ id: UUID) -> DecodedImage? {
        cache.object(forKey: id as NSUUID)?.image
    }

    func thumbnail(for id: UUID, from source: ImageSource, maxPixelSize: Int) async -> DecodedImage? {
        await image(for: id) {
            await Task.detached(priority: .userInitiated) { source.decode(maxPixelSize: maxPixelSize) }.value
        }
    }

    func image(for id: UUID, make: @Sendable () async -> DecodedImage?) async -> DecodedImage? {
        if let cached = cached(id) { return cached }
        let image = await make()
        if let image { cache.setObject(Entry(image), forKey: id as NSUUID) }
        return image
    }
}

// MARK: - Layout

struct WrappingRow: Layout {
    var spacing: CGFloat
    var maxItemWidth: CGFloat
    /// `.trailing` moves each line to the right edge; anything else keeps the left.
    var alignment = HorizontalAlignment.leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = place(subviews, width: proposal.width ?? .infinity)
        let width = frames.map(\.maxX).max() ?? 0
        let height = frames.map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = place(subviews, width: bounds.width)
        let lineEnds = Dictionary(frames.map { ($0.minY, $0.maxX) }, uniquingKeysWith: max)
        for (subview, frame) in zip(subviews, frames) {
            let shift = alignment == .trailing ? bounds.width - lineEnds[frame.minY, default: bounds.width] : 0
            subview.place(at: CGPoint(x: bounds.minX + frame.minX + shift, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: min(width, maxItemWidth), height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return frames
    }
}
