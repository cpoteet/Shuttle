import Foundation

/// Chunks may end anywhere; a line is returned once, whole, when its newline arrives.
package struct NDJSONLineBuffer {
    private var pending = Data()
    /// Bytes at the front of `pending` already known to contain no newline.
    private var scanned = 0

    package init() {}

    /// Returns every complete, non-empty line that `data` finishes (without the newline).
    package mutating func append(_ data: Data) -> [Data] {
        pending.append(data)
        var lines: [Data] = []
        var lineStart = 0
        let newlines: [Int] = pending.withUnsafeBytes { raw in
            var found: [Int] = []
            var i = scanned
            while i < raw.count, let base = raw.baseAddress {
                guard let hit = memchr(base + i, 0x0A, raw.count - i) else { break }
                let offset = base.distance(to: UnsafeRawPointer(hit))
                found.append(offset)
                i = offset + 1
            }
            return found
        }
        for newline in newlines {
            var end = newline
            if end > lineStart, pending[pending.startIndex + end - 1] == 0x0D { end -= 1 }
            if end > lineStart {
                lines.append(pending.subdata(in: (pending.startIndex + lineStart)..<(pending.startIndex + end)))
            }
            lineStart = newline + 1
        }
        if lineStart == pending.count {
            // A long line's room would otherwise be kept.
            pending = Data()
        } else if lineStart > 0 {
            pending.removeSubrange(pending.startIndex..<(pending.startIndex + lineStart))
        }
        scanned = pending.count
        return lines
    }

    /// The trailing partial line at end of stream, if any.
    package mutating func finish() -> Data? {
        var rest = pending
        pending = Data()
        scanned = 0
        if rest.last == 0x0D { rest.removeLast() }
        return rest.isEmpty ? nil : rest
    }
}
