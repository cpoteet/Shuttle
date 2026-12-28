import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct AttachmentProblem: Error, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

// See docs/notes/implementation-notes.md#attachment-intake
public struct AttachmentIntake: Sendable {
    public enum Outcome: Equatable, Sendable {
        case attachment(Attachment)
        case extraFolder(URL)
        case refused(String)
    }

    static let pastedImageName = "Pasted image.png"
    static let maxPixelSize = 2000
    static let maxImageBytes = 1_500_000
    static let jpegQuality = 0.85
    static let maxDocumentBytes = 30_000_000

    private static let sentAsIs: [String: String] = [
        UTType.png.identifier: "image/png",
        UTType.jpeg.identifier: "image/jpeg",
        UTType.gif.identifier: "image/gif",
        UTType.webP.identifier: "image/webp",
    ]

    private let store: URL

    public init(store: URL) {
        self.store = store
    }

    // MARK: - Intake

    public func intake(fileURL: URL) -> Outcome {
        let url = fileURL.standardizedFileURL
        let name = url.lastPathComponent
        let resolved = url.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory),
              FileManager.default.isReadableFile(atPath: resolved.path)
        else { return .refused(Self.cantRead(name)) }
        if isDirectory.boolValue { return .extraFolder(url) }

        let type = (try? resolved.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .pdf) == true {
            let size = (try? resolved.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= Self.maxDocumentBytes else { return .refused("\(name) is larger than 30 MB.") }
            return .attachment(Attachment(kind: .document, name: name, mediaType: "application/pdf",
                                          fileURL: url, data: nil))
        }
        if type?.conforms(to: .image) == true,
           let source = Self.imageSource(CGImageSourceCreateWithURL(resolved as CFURL, nil)) {
            if let mediaType = Self.mediaTypeSentAsIs(source) {
                return .attachment(Attachment(kind: .image, name: name, mediaType: mediaType, fileURL: url, data: nil))
            }
            guard let png = Self.pngData(from: source), let stored = save(png, pathExtension: "png")
            else { return .refused(Self.cantRead(name)) }
            return .attachment(Attachment(kind: .image, name: name, mediaType: "image/png", fileURL: stored, data: nil))
        }
        return .attachment(Attachment(kind: .file, name: name, mediaType: nil, fileURL: url, data: nil))
    }

    public func intake(imageData: Data, typeIdentifier: String) -> Outcome {
        let name = Self.pastedImageName
        let hint = [kCGImageSourceTypeIdentifierHint: typeIdentifier] as CFDictionary
        guard let source = Self.imageSource(CGImageSourceCreateWithData(imageData as CFData, hint))
        else { return .refused(Self.cantRead(name)) }
        let isPNG = CGImageSourceGetType(source) as String? == UTType.png.identifier
        guard let png = isPNG ? imageData : Self.pngData(from: source), let stored = save(png, pathExtension: "png")
        else { return .refused(Self.cantRead(name)) }
        return .attachment(Attachment(kind: .image, name: name, mediaType: "image/png", fileURL: stored, data: nil))
    }

    // MARK: - Send

    public func prepareForSend(_ attachments: [Attachment]) -> Result<[Attachment], AttachmentProblem> {
        var prepared: [Attachment] = []
        for attachment in attachments {
            switch prepare(attachment) {
            case .success(let ready): prepared.append(ready)
            case .failure(let problem): return .failure(problem)
            }
        }
        return .success(prepared)
    }

    private func prepare(_ attachment: Attachment) -> Result<Attachment, AttachmentProblem> {
        guard let url = attachment.fileURL else { return .success(attachment) }
        let name = attachment.name
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure(AttachmentProblem("\(name) is no longer there."))
        }
        if attachment.kind == .file { return .success(attachment) }

        guard let data = attachment.data ?? (try? Data(contentsOf: url)) else {
            return .failure(AttachmentProblem(Self.cantRead(name)))
        }
        if attachment.kind == .document {
            return .success(Attachment(id: attachment.id, kind: .document, name: name,
                                       mediaType: attachment.mediaType, fileURL: url, data: data))
        }

        guard let source = Self.imageSource(CGImageSourceCreateWithData(data as CFData, nil)),
              let longestEdge = Self.longestEdge(source)
        else { return .failure(AttachmentProblem(Self.cantRead(name))) }
        guard longestEdge > Self.maxPixelSize || data.count > Self.maxImageBytes else {
            return .success(Attachment(id: attachment.id, kind: .image, name: name,
                                       mediaType: attachment.mediaType, fileURL: url, data: data))
        }
        guard let image = Self.decode(source, maxPixelSize: min(longestEdge, Self.maxPixelSize)),
              let jpeg = Self.jpegData(from: image),
              let stored = save(jpeg, pathExtension: "jpg")
        else { return .failure(AttachmentProblem(Self.cantRead(name))) }
        return .success(Attachment(id: attachment.id, kind: .image, name: name, mediaType: "image/jpeg",
                                   fileURL: stored, data: jpeg))
    }

    // MARK: - Store

    /// The attachment's own file, else one with its bytes; nil when it has neither.
    public func storedFile(of attachment: Attachment) -> URL? {
        if let url = attachment.fileURL { return url }
        guard let data = attachment.data else { return nil }
        let type = attachment.mediaType.flatMap { UTType(mimeType: $0) }
        return save(data, name: attachment.id.uuidString, pathExtension: type?.preferredFilenameExtension ?? "bin")
    }

    public func removeStoredFiles(olderThan date: Date, keeping kept: [URL] = []) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: store, includingPropertiesForKeys: keys)
        else { return }
        let kept = Set(kept.map { $0.resolvingSymlinksInPath().path })
        for file in files where !kept.contains(file.resolvingSymlinksInPath().path) {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified < date else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// A name that is taken already holds the same bytes.
    private func save(_ data: Data, name: String = UUID().uuidString, pathExtension: String) -> URL? {
        do {
            try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
            let url = store.appendingPathComponent(name).appendingPathExtension(pathExtension).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.path) { return url }
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - ImageIO

    private static func cantRead(_ name: String) -> String {
        "\(name) can't be read."
    }

    private static func imageSource(_ source: CGImageSource?) -> CGImageSource? {
        guard let source, CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0,
              longestEdge(source) != nil
        else { return nil }
        return source
    }

    private static func mediaTypeSentAsIs(_ source: CGImageSource) -> String? {
        guard let type = CGImageSourceGetType(source) as String? else { return nil }
        return sentAsIs[type]
    }

    private static func longestEdge(_ source: CGImageSource) -> Int? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { return nil }
        return max(width, height)
    }

    private static func decode(_ source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func pngData(from source: CGImageSource) -> Data? {
        guard let longestEdge = longestEdge(source), let image = decode(source, maxPixelSize: longestEdge)
        else { return nil }
        return encode(image, as: .png, options: [:])
    }

    private static func jpegData(from image: CGImage) -> Data? {
        encode(image, as: .jpeg, options: [
            kCGImageDestinationLossyCompressionQuality: jpegQuality,
            kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1),
        ])
    }

    private static func encode(_ image: CGImage, as type: UTType, options: [CFString: Any]) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
