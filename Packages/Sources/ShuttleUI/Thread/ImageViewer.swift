import AppKit
import ShuttleCore
import SwiftUI
import UniformTypeIdentifiers

struct ImageViewer: View {
    let attachment: ThreadAttachment
    let source: ImageSource
    let size: CGSize

    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @State private var image: DecodedImage?
    @State private var failed = false
    @State private var problem: String?

    nonisolated static let maxPixelSize = 8_192

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { dismiss() }
                if let image {
                    Image(decorative: image.cgImage, scale: displayScale)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: CGFloat(image.cgImage.width) / displayScale,
                               maxHeight: CGFloat(image.cgImage.height) / displayScale)
                        .accessibilityLabel(attachment.name)
                } else if failed {
                    Text("This image can't be shown.")
                        .foregroundStyle(ShuttleTheme.secondaryText)
                } else {
                    ProgressView()
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) {
                Text(verbatim: problem ?? attachment.name)
                    .font(.system(size: TypeSize.detail))
                    .foregroundStyle(problem == nil ? ShuttleTheme.secondaryText : ShuttleTheme.error)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Open in Preview", action: openInPreview)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: size.width, height: size.height)
        .task {
            let source = source
            image = await Task.detached(priority: .userInitiated) {
                source.decode(maxPixelSize: Self.maxPixelSize)
            }.value
            failed = image == nil
        }
    }

    private func openInPreview() {
        do {
            guard let url = try Self.file(for: attachment, source: source,
                                          in: FileManager.default.temporaryDirectory
                                              .appending(path: "Shuttle Images", directoryHint: .isDirectory))
            else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            if let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") {
                NSWorkspace.shared.open([url], withApplicationAt: preview, configuration: configuration)
            } else {
                NSWorkspace.shared.open(url)
            }
        } catch {
            problem = "The image couldn't be saved for Preview."
        }
    }

    /// The image's own file, or its bytes written to `directory` when it has none (a history image).
    nonisolated static func file(for attachment: ThreadAttachment, source: ImageSource,
                                 in directory: URL) throws -> URL? {
        if let url = source.fileURL { return url }
        guard let data = source.data else { return nil }
        let pathExtension = attachment.mediaType.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension } ?? "png"
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: attachment.id.uuidString.lowercased() + "." + pathExtension)
        try data.write(to: url, options: .atomic)
        return url
    }
}
