import CryptoKit
import Foundation
import UniformTypeIdentifiers

// See docs/notes/implementation-notes.md#copies-of-shown-pictures
final class ShownPictures: Sendable {
    static let longestUnopened: TimeInterval = 180 * 86400

    private let root: URL
    private let queue = DispatchQueue(label: "Shuttle.ShownPictures", qos: .utility)

    init(storage: URL) {
        root = storage.appending(path: "Shown Pictures", directoryHint: .isDirectory)
    }

    /// Copies the pictures in temporary folders that the replies among `items` show or link to. One that is gone comes
    /// from the copies of `original`, the session this one was forked from.
    func keep(_ items: [ThreadItem], of sessionID: String, original: String? = nil, outside folders: [URL]) {
        guard let own = folder(of: sessionID) else { return }
        let copied = original.flatMap(folder)
        queue.async {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: own.path)
            for case .assistant(_, let text) in items where text.contains("/tmp/") || text.contains("/var/") {
                for (link, _) in MarkdownLinks.matches(in: text) {
                    let paths = Self.paths(link.destination)
                    if let path = paths.first(where: FileManager.default.fileExists) {
                        guard Self.isPicture(path), ChangedFiles.isScratch(path, outside: folders) else { continue }
                        Self.copy(path, to: Self.place(of: path, in: own))
                    } else if let copied {
                        for path in paths where !FileManager.default.fileExists(atPath: Self.place(of: path, in: own).path) {
                            Self.copy(Self.place(of: path, in: copied).path, to: Self.place(of: path, in: own))
                        }
                    }
                }
            }
        }
    }

    func copy(of destination: String, in sessionID: String) -> URL? {
        guard let own = folder(of: sessionID) else { return nil }
        return Self.paths(destination).lazy.map { Self.place(of: $0, in: own) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func remove(_ sessionID: String) {
        guard let own = folder(of: sessionID) else { return }
        queue.async { try? FileManager.default.removeItem(at: own) }
    }

    /// For threads that were deleted outside Shuttle, which nothing reports.
    func removeUnopened(since date: Date) {
        queue.async { [root] in
            let folders = (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for folder in folders {
                guard let opened = try? folder.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate, opened < date else { continue }
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    func written() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    /// Blocks until everything asked for before the call is done.
    func writtenNow() {
        queue.sync {}
    }

    /// The paths a link may mean, each written in one way.
    static func paths(_ destination: String) -> [String] {
        let written = destination.hasPrefix("file:")
            ? URL(string: destination)?.path(percentEncoded: true) ?? "" : destination
        return [written, written.removingPercentEncoding ?? written].filter { $0.hasPrefix("/") }.map {
            let path = ($0 as NSString).standardizingPath
            return path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
        }
    }

    private func folder(of sessionID: String) -> URL? {
        ActivityStore.isPlainName(sessionID) ? root.appending(path: sessionID, directoryHint: .isDirectory) : nil
    }

    /// Under its own name, as "Show in Finder" and Preview show it.
    private static func place(of path: String, in folder: URL) -> URL {
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: digest, directoryHint: .isDirectory)
            .appending(path: (path as NSString).lastPathComponent, directoryHint: .notDirectory)
    }

    private static func isPicture(_ path: String) -> Bool {
        UTType(filenameExtension: (path as NSString).pathExtension.lowercased())?.conforms(to: .image) == true
    }

    private static func copy(_ path: String, to place: URL) {
        let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard let found = state(of: source), found.isRegularFile == true else { return }
        if let kept = state(of: place), kept.contentModificationDate == found.contentModificationDate,
           kept.fileSize == found.fileSize { return }
        let folder = place.deletingLastPathComponent()
        let partial = folder.appending(path: "." + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: partial)
            guard rename(partial.path, place.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            try? FileManager.default.removeItem(at: partial)
        }
    }

    private static func state(of file: URL) -> URLResourceValues? {
        var file = file
        file.removeAllCachedResourceValues()
        return try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
    }
}

/// Finds what is left of a picture whose file is gone: Shuttle's own copy, else what the agent saw when it looked.
@MainActor public final class PictureFinder {
    private weak var model: SessionModel?
    private var store: ShownPictures?
    private var sessionIDs: [String] = []

    package init(model: SessionModel) {
        self.model = model
    }

    /// The session's own id, then that of the one it was forked from.
    func use(_ store: ShownPictures, of sessionIDs: [String]) {
        self.store = store
        self.sessionIDs = sessionIDs
    }

    public func find(_ destination: String) -> Attachment? {
        if let copy = sessionIDs.lazy.compactMap({ self.store?.copy(of: destination, in: $0) }).first {
            return ResultImage.onDisk(copy.path, name: copy.lastPathComponent)
        }
        for path in ShownPictures.paths(destination) {
            guard let look = model?.look(at: path) else { continue }
            let isThere = look.fileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? (look.data != nil)
            guard isThere else { continue }
            return Attachment(id: look.id, kind: .image, name: (path as NSString).lastPathComponent,
                              mediaType: look.mediaType, fileURL: look.fileURL, data: look.data)
        }
        return nil
    }
}
