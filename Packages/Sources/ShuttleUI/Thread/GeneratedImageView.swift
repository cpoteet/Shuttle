import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#pictures-in-tool-results
struct GeneratedImageView: View {
    let result: ToolResult?
    let isRunning: Bool

    static let largest = CGSize(width: 680, height: 520)

    var body: some View {
        if let image = result?.images.first {
            LargeImage(image).id(image.id)
        } else if let status = Self.status(of: result, isRunning: isRunning) {
            HStack(spacing: 8) {
                if result == nil && isRunning {
                    ProgressView().controlSize(.mini).frame(width: 16, height: 16)
                } else {
                    Image(systemName: "photo")
                        .font(.symbol(12, .medium))
                        .frame(width: 16, height: 16)
                }
                Text(verbatim: status).font(.system(size: TypeSize.body))
            }
            .foregroundStyle(result?.isError == true ? ShuttleTheme.error : ShuttleTheme.secondaryText)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(ShuttleTheme.rowBackground, in: ShuttleTheme.blockShape)
            .overlay(ShuttleTheme.blockShape.strokeBorder(ShuttleTheme.hairline, lineWidth: 0.5))
            .accessibilityElement(children: .combine)
        }
    }

    static func status(of result: ToolResult?, isRunning: Bool) -> String? {
        guard let result else { return isRunning ? "Generating an image…" : "The image wasn't finished." }
        guard result.images.isEmpty else { return nil }
        return result.text ?? "The image couldn't be generated."
    }

    static func fitted(_ pixels: CGSize) -> CGSize {
        let scale = min(1, largest.width / pixels.width, largest.height / pixels.height)
        return CGSize(width: pixels.width * scale, height: pixels.height * scale)
    }
}

/// A picture at reading size, which a click opens.
struct LargeImage: View {
    private let attachment: ThreadAttachment
    private let source: ImageSource
    private let size: CGSize

    @State private var image: DecodedImage?
    @State private var failed = false
    @Environment(\.imageRelay) private var relay

    init(_ attachment: Attachment) {
        self.attachment = ThreadAttachment(attachment)
        source = ImageSource(self.attachment, bytes: { attachment.data })
        size = source.pixelSize().map(GeneratedImageView.fitted) ?? CGSize(width: 320, height: 180)
        _image = State(initialValue: ThumbnailCache.large.cached(attachment.id))
    }

    var body: some View {
        Button(action: open) { label }
            .buttonStyle(.plain)
            .contextMenu { if let file = attachment.fileURL { FileMenu(file: file) } }
            .accessibilityLabel(attachment.name)
            .accessibilityHint("Opens the image")
            .task(load)
    }

    private func open() {
        if let relay {
            relay.onOpen(attachment, source)
        } else if let file = attachment.fileURL {
            LocalFile.open(file, opens: LocalFile.canOpen(file))
        }
    }

    private var label: some View {
        ShuttleTheme.rowBackground
            .overlay {
                if let image {
                    Image(decorative: image.cgImage, scale: 2).resizable()
                } else if failed {
                    Text("This image can't be shown.")
                        .font(.system(size: TypeSize.body))
                        .foregroundStyle(ShuttleTheme.secondaryText)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .aspectRatio(size, contentMode: .fit)
            .frame(maxWidth: size.width)
            .clipShape(AttachmentThumbnails.shape)
            .overlay(AttachmentThumbnails.shape.strokeBorder(ShuttleTheme.hairline, lineWidth: 1))
            .contentShape(AttachmentThumbnails.shape)
    }

    @Sendable private func load() async {
        guard image == nil else { return }
        let longest = max(GeneratedImageView.largest.width, GeneratedImageView.largest.height)
        image = await ThumbnailCache.large.thumbnail(for: attachment.id, from: source, maxPixelSize: Int(longest * 2))
        failed = image == nil
    }
}

/// Lets a picture deep in a row open the thread's viewer.
final class ImageRelay {
    var onOpen: (ThreadAttachment, ImageSource) -> Void = { _, _ in }
}

extension EnvironmentValues {
    @Entry var imageRelay: ImageRelay?
}
