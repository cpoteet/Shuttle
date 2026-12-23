import CryptoKit
import Foundation
import UniformTypeIdentifiers

// See docs/notes/implementation-notes.md#pictures-in-tool-results
public enum ResultImage {
    public static let folder = FileManager.default.temporaryDirectory
        .appending(path: "Shuttle Images", directoryHint: .isDirectory)

    /// `path` as a plain path or a `file:` URL; nil when nothing is there.
    public static func onDisk(_ path: String, name: String) -> Attachment? {
        let url = path.hasPrefix("file:") ? URL(string: path) : URL(fileURLWithPath: path)
        guard let url, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        let file = URL(fileURLWithPath: url.path(percentEncoded: false))
        let written = try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        let version = file.path + "\n\(written?.timeIntervalSince1970 ?? 0)"
        return Attachment(id: id(SHA256.hash(data: Data(version.utf8))), kind: .image, name: name, mediaType: nil,
                          fileURL: file, data: nil)
    }

    /// Written to a file named after its content; the bytes stay in memory only when that fails.
    public static func stored(base64: String, mediaType: String?, name: String,
                              in folder: URL = folder) -> Attachment? {
        guard let data = Data(base64Encoded: base64), !data.isEmpty else { return nil }
        let digest = SHA256.hash(data: data)
        let pathExtension = mediaType.flatMap { UTType(mimeType: $0)?.preferredFilenameExtension } ?? "png"
        let file = folder.appending(path: digest.map { String(format: "%02x", $0) }.joined() + "." + pathExtension)
        let isWritten = write(data, to: file)
        return Attachment(id: id(digest), kind: .image, name: name, mediaType: mediaType,
                          fileURL: isWritten ? file : nil, data: isWritten ? nil : data)
    }

    private static func write(_ data: Data, to file: URL) -> Bool {
        if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) { return true }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func id(_ digest: SHA256.Digest) -> UUID {
        digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}

extension [Attachment] {
    /// In order, each picture once: views tell them apart by id.
    package var uniqued: [Attachment] {
        var seen: Set<UUID> = []
        return filter { seen.insert($0.id).inserted }
    }
}
