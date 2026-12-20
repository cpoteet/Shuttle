// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcCore/CLISession/CLISessionStore.swift, Apache License 2.0. Changed: logic only (project folder name, cwd probe), rewritten with cached directory and file probes.

import Foundation
import Synchronization

// See docs/notes/implementation-notes.md#reading-the-clis-session-history
enum ClaudeProjectDirectory {
    private static let probedLines = 100
    private static let directoryFolders = StampedCache<Date?, Set<String>>()
    private static let fileFolders = StampedCache<FileStamp, String?>()

    /// Shuttle's guess at the directory name the CLI derives from the folder path; `cwd` confirms it.
    static func candidateName(for folder: URL) -> String {
        String(folder.standardizedFileURL.path.precomposedStringWithCanonicalMapping.utf16.map { unit -> Character in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: Character(Unicode.Scalar(UInt8(unit)))
            default: "-"
            }
        })
    }

    static func projectDirectory(for folder: URL, root: URL) -> URL {
        root.appendingPathComponent(candidateName(for: folder), isDirectory: true)
    }

    /// The directories under `root` where at least one session ran in `folder`.
    static func directories(for folder: URL, root: URL) -> [URL] {
        let path = folder.standardizedFileURL.path
        let all = subdirectories(of: root)
        let candidate = candidateName(for: folder)
        let named = all.filter { $0.lastPathComponent == candidate || $0.lastPathComponent.hasPrefix(candidate + ".") }
        let confirmed = named.filter { recordedFolders(in: $0).contains(path) }
        if !confirmed.isEmpty { return confirmed }
        return all.filter { recordedFolders(in: $0).contains(path) }
    }

    struct SessionFile {
        let id: String
        let url: URL
        let modified: Date
        let size: Int

        var stamp: FileStamp { FileStamp(modified: modified, size: size) }
    }

    /// The folder's `<uuid>.jsonl` files, newest first within each directory. A file without a `cwd` counts.
    static func sessionFiles(for folder: URL, root: URL) -> [SessionFile] {
        let path = folder.standardizedFileURL.path
        return directories(for: folder, root: root).flatMap { directory in
            jsonlFiles(in: directory).filter { file in
                UUID(uuidString: file.id) != nil && (recordedFolder(of: file) ?? path) == path
            }
        }
    }

    // MARK: - Helpers

    private static func subdirectories(of root: URL) -> [URL] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: .skipsHiddenFiles)) ?? []
        return entries.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func jsonlFiles(in directory: URL) -> [SessionFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        return entries.compactMap { url -> SessionFile? in
            guard url.pathExtension == "jsonl", let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { return nil }
            return SessionFile(id: url.deletingPathExtension().lastPathComponent, url: url,
                               modified: values.contentModificationDate ?? .distantPast, size: values.fileSize ?? 0)
        }
        .sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.id < $1.id }
    }

    /// Kept for the directory's modification date only when every file had a `cwd`.
    private static func recordedFolders(in directory: URL) -> Set<String> {
        let modified = try? directory.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return directoryFolders.value(for: directory.path, stamp: modified) {
            let folders = jsonlFiles(in: directory).map(recordedFolder(of:))
            return (Set(folders.compactMap { $0 }), keep: !folders.contains(nil))
        }
    }

    private static func recordedFolder(of file: SessionFile) -> String? {
        fileFolders.value(for: file.url.path, stamp: file.stamp) {
            var found: String?
            JSONLines.forEachLine(of: file.url, limit: probedLines) { line in
                guard line.range(of: Data(#""cwd""#.utf8)) != nil,
                      let cwd = (try? JSONDecoder().decode(CwdLine.self, from: line))?.cwd, !cwd.isEmpty else {
                    return true
                }
                found = URL(fileURLWithPath: cwd).standardizedFileURL.path
                return false
            }
            return (found, keep: found != nil)
        }
    }

    private struct CwdLine: Decodable {
        let cwd: String?
        init(from decoder: Decoder) throws {
            cwd = try decoder.container(keyedBy: CodingKeys.self).lenient(String.self, forKey: .cwd)
        }
        enum CodingKeys: String, CodingKey { case cwd }
    }
}

struct FileStamp: Equatable, Sendable {
    let modified: Date
    let size: Int
}

final class StampedCache<Stamp: Equatable & Sendable, Value: Sendable>: Sendable {
    private let entries = Mutex<[String: (stamp: Stamp, value: Value)]>([:])

    func value(for key: String, stamp: Stamp, read: () -> (value: Value, keep: Bool)) -> Value {
        if let hit = entries.withLock({ $0[key] }), hit.stamp == stamp { return hit.value }
        let read = read()
        entries.withLock { $0[key] = read.keep ? (stamp, read.value) : nil }
        return read.value
    }
}

enum JSONLines {
    private static let chunkSize = 16 * 1024

    static func forEachLine(of file: URL, limit: Int, _ visit: (Data) -> Bool) {
        guard limit > 0, let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        var buffer = Data()
        var lineStart = 0
        var searched = 0
        var count = 0
        while let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty {
            buffer.append(chunk)
            while let newline = newlineOffset(in: buffer, from: searched) {
                count += 1
                if !visit(buffer.subdata(in: lineStart..<newline)) || count == limit { return }
                lineStart = newline + 1
                searched = lineStart
            }
            searched = buffer.count
            // Dropping read lines only once they fill half the buffer keeps the copying linear.
            if lineStart > 0 && lineStart * 2 >= buffer.count {
                buffer = buffer.subdata(in: lineStart..<buffer.count)
                searched -= lineStart
                lineStart = 0
            }
        }
        if lineStart < buffer.count { _ = visit(buffer.subdata(in: lineStart..<buffer.count)) }
    }

    private static func newlineOffset(in data: Data, from offset: Int) -> Int? {
        guard offset < data.count else { return nil }
        return data.withUnsafeBytes { raw -> Int? in
            guard let base = raw.baseAddress, let found = memchr(base + offset, 0x0A, raw.count - offset) else {
                return nil
            }
            return base.distance(to: UnsafeRawPointer(found))
        }
    }

    static func wholeLines(inLast bytes: Int, of file: URL) -> [Data] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return [] }
        let offset = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        guard (try? handle.seek(toOffset: offset)) != nil, var data = try? handle.readToEnd() else { return [] }
        if offset > 0 {
            guard let newline = data.firstIndex(of: 0x0A) else { return [] }
            data = data.subdata(in: (newline + 1)..<data.endIndex)
        }
        return data.split(separator: 0x0A).map { Data($0) }
    }
}
