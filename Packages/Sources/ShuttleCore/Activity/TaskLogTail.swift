import Foundation

// See docs/notes/implementation-notes.md#activity-panel
public enum TaskLogTail {
    public static func lines(of url: URL, maxBytes: Int, count: Int, keepsBlankLines: Bool = false) -> [String]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let start = end > UInt64(max(maxBytes, 0)) ? end - UInt64(max(maxBytes, 0)) : 0
        let readFrom = start > 0 ? start - 1 : 0
        var data: Data
        do {
            try handle.seek(toOffset: readFrom)
            data = try handle.read(upToCount: Int(end - readFrom)) ?? Data()
        } catch {
            return nil
        }
        var cutLine = false
        if start > 0, let first = data.first {
            cutLine = first != UInt8(ascii: "\n")
            data = data.dropFirst()
        }
        if keepsBlankLines, data.last == UInt8(ascii: "\n") { data = data.dropLast() }
        guard !data.isEmpty else { return [] }
        var shown: [String?] = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { bytes in
            let redrawn = bytes.split(separator: UInt8(ascii: "\r")).last.map { String(decoding: $0, as: UTF8.self) }
            if keepsBlankLines { return redrawn ?? "" }
            return redrawn.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        }
        if cutLine, shown.dropFirst().contains(where: { $0 != nil }) { shown.removeFirst() }
        return Array(shown.compactMap { $0 }.suffix(max(count, 0)))
    }
}
