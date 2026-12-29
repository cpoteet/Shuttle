// Copied from Clarc (https://github.com/ttnear/Clarc), Packages/Sources/ClarcCore/CLISession/CLISessionStore.swift, Apache License 2.0. Changed: logic only (project folder name, cwd probe), rewritten with cached directory and file probes.

import Foundation
import Synchronization

// See docs/notes/implementation-notes.md#reading-the-clis-session-history
enum ClaudeProjectDirectory {
    private static let probedLines = 100
    private static let cwdKey = BytePattern(#""cwd""#)
    private static let rootDirectories = StampedCache<Date?, [Directory]>()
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

    /// The directories under `root` holding at least one session that began in `folder`.
    static func directories(for folder: URL, root: URL) -> [URL] {
        directories(for: folder, among: subdirectories(of: root)).map(\.url)
    }

    private static func directories(for folder: URL, among all: [Directory]) -> [Directory] {
        let path = folder.standardizedFileURL.path
        return all.filter { recordedFolders(in: $0).contains(path) }
    }

    /// Those the CLI writes the folder's new sessions to; the others only hold sessions that moved there.
    private static func ownDirectories(of folder: URL, among counted: [Directory]) -> [Directory] {
        let candidate = candidateName(for: folder)
        let named = counted.filter { $0.name == candidate || $0.name.hasPrefix(candidate + ".") }
        return named.isEmpty ? counted : named
    }

    /// Its name and path are read once: `URL` works each out anew every time.
    struct Directory: Sendable {
        let url: URL
        let name: String
        let path: String
    }

    struct SessionFile {
        let id: String
        let url: URL
        let modified: Date
        let size: Int

        var stamp: FileStamp { FileStamp(modified: modified, size: size) }
    }

    /// The folder's `<uuid>.jsonl` files, newest first within each directory. One without a `cwd` counts in its own.
    static func sessionFiles(for folder: URL, root: URL) -> [SessionFile] {
        sessionFiles(for: folder, among: subdirectories(of: root))
    }

    /// `all` is `subdirectories(of:)`, read once for several folders.
    static func sessionFiles(for folder: URL, among all: [Directory]) -> [SessionFile] {
        let path = folder.standardizedFileURL.path
        let counted = directories(for: folder, among: all)
        let own = Set(ownDirectories(of: folder, among: counted).map(\.path))
        return counted.flatMap { directory in
            let unrecorded = own.contains(directory.path) ? path : nil
            return jsonlFiles(in: directory.url).filter { file in
                UUID(uuidString: file.id) != nil && (recordedFolder(of: file) ?? unrecorded) == path
            }
        }
    }

    // MARK: - Helpers

    /// By name. Kept for the root's modification date, which a directory added, removed or renamed changes.
    static func subdirectories(of root: URL) -> [Directory] {
        rootDirectories.value(for: root.path, stamp: modificationDate(ofPath: root.path)) {
            let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)
            let directories = (entries ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .map { Directory(url: $0, name: $0.lastPathComponent, path: $0.path) }
                .sorted { $0.name < $1.name }
            return (directories, keep: entries != nil)
        }
    }

    private static func modificationDate(ofPath path: String) -> Date? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        let modified = info.st_mtimespec
        return Date(timeIntervalSince1970: Double(modified.tv_sec) + Double(modified.tv_nsec) / 1e9)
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
    private static func recordedFolders(in directory: Directory) -> Set<String> {
        directoryFolders.value(for: directory.path, stamp: modificationDate(ofPath: directory.path)) {
            let folders = jsonlFiles(in: directory.url).map(recordedFolder(of:))
            return (Set(folders.compactMap { $0 }), keep: !folders.contains(nil))
        }
    }

    private static func recordedFolder(of file: SessionFile) -> String? {
        fileFolders.value(for: file.url.path, stamp: file.stamp) {
            var found: String?
            JSONLines.forEachLine(of: file.url, limit: probedLines) { line in
                guard cwdKey.isIn(line),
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

struct FileStamp: Equatable, Sendable, Codable {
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

/// A search for fixed bytes, several times faster than `Data.range(of:)`.
struct BytePattern: Sendable {
    private let bytes: [UInt8]

    init(_ text: String) { bytes = Array(text.utf8) }

    func isIn(_ data: Data) -> Bool {
        data.withUnsafeBytes { memmem($0.baseAddress, $0.count, bytes, bytes.count) != nil }
    }
}

/// A file read with system calls: `FileHandle` hands out autoreleased data, which piles up over a listing.
private final class ReadableFile {
    private let descriptor: Int32

    init?(_ url: URL) {
        descriptor = Darwin.open(url.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        if descriptor < 0 { return nil }
    }

    deinit { Darwin.close(descriptor) }

    var size: Int {
        var info = stat()
        return fstat(descriptor, &info) == 0 ? Int(info.st_size) : 0
    }

    /// Appends up to `count` bytes from `offset`; false at the end of the file or when it can't be read.
    func read(_ count: Int, at offset: Int, into data: inout Data) -> Bool {
        let start = data.count
        data.count += count
        var filled = 0
        while filled < count {
            let got = data.withUnsafeMutableBytes { bytes in
                pread(descriptor, bytes.baseAddress.map { $0 + start + filled }, count - filled, off_t(offset + filled))
            }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { break }
            filled += got
        }
        data.count = start + filled
        return filled > 0
    }
}

enum JSONLines {
    private static let chunkSize = 16 * 1024
    private static let largestStep = 1024 * 1024

    static func forEachLine(of file: URL, limit: Int, _ visit: (Data) -> Bool) {
        guard limit > 0, let file = ReadableFile(file) else { return }
        var buffer = Data()
        var offset = 0
        var lineStart = 0
        var searched = 0
        var count = 0
        while file.read(chunkSize, at: offset, into: &buffer) {
            offset += buffer.count - searched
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

    private static func lastNewlineOffset(in data: Data, before end: Int) -> Int? {
        data.withUnsafeBytes { raw in raw[..<end].lastIndex(of: 0x0A) }
    }

    static func wholeLines(inLast bytes: Int, of file: URL) -> [Data] {
        guard let file = ReadableFile(file) else { return [] }
        let size = file.size
        let offset = max(0, size - bytes)
        var data = Data()
        guard file.read(size - offset, at: offset, into: &data) else { return [] }
        if offset > 0 {
            guard let newline = newlineOffset(in: data, from: 0) else { return [] }
            data = data.subdata(in: (newline + 1)..<data.count)
        }
        var lines: [Data] = []
        forEachLine(in: data) { lines.append($0) }
        return lines
    }

    /// Every line that isn't empty; far faster than `Data.split`, which tests each byte on its own.
    static func forEachLine(in data: Data, _ visit: (Data) -> Void) {
        let base = data.startIndex
        var start = 0
        while start < data.count {
            let end = newlineOffset(in: data, from: start) ?? data.count
            if end > start { visit(data.subdata(in: (base + start)..<(base + end))) }
            start = end + 1
        }
    }

    /// The file's lines, last first, until `visit` returns false; holds no more than the step being read and one line.
    static func forEachLineFromTheEnd(of file: URL, _ visit: (Data) -> Bool) {
        guard let file = ReadableFile(file) else { return }
        var end = file.size
        var step = 64 * 1024
        /// The end of a line whose start lies before `end`.
        var cutLine = Data()
        while end > 0 {
            let start = max(0, end - step)
            var data = Data()
            guard file.read(end - start, at: start, into: &data) else { return }
            var lineEnd = data.count + cutLine.count
            var searchEnd = data.count
            data.append(cutLine)
            while let newline = lastNewlineOffset(in: data, before: searchEnd) {
                if newline + 1 < lineEnd, !visit(data.subdata(in: (newline + 1)..<lineEnd)) { return }
                lineEnd = newline
                searchEnd = newline
            }
            // A line longer than the step is copied again with each one, so the steps keep growing until its start.
            step = searchEnd == data.count - cutLine.count ? step * 2 : min(step * 2, largestStep)
            cutLine = data.subdata(in: 0..<lineEnd)
            end = start
        }
        if !cutLine.isEmpty { _ = visit(cutLine) }
    }
}
