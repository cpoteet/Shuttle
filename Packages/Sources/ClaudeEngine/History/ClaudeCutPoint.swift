import Foundation

// See docs/notes/implementation-notes.md#forking-and-going-back
enum ClaudeCutPoint: Equatable {
    /// The last line to keep.
    case after(String)
    /// Nothing was said before the message.
    case start
    /// The file doesn't hold the message.
    case unknown

    private struct Line {
        let parent: String?
        let isSaid: Bool
    }

    private static let uuidKey = BytePattern(#""uuid""#)
    private static let names: Set<String> = ["uuid", "parentUuid", "logicalParentUuid", "type"]

    static func find(before message: UUID, in file: Data) -> ClaudeCutPoint {
        var lines: [String: Line] = [:]
        JSONLines.forEachLine(in: file) { data in
            guard uuidKey.isIn(data), let fields = JSONFields.read(names, in: data),
                  let id = string(fields["uuid"]), lines[id] == nil else { return }
            lines[id] = Line(parent: string(fields["parentUuid"]) ?? string(fields["logicalParentUuid"]),
                             isSaid: ["user", "assistant"].contains(string(fields["type"])))
        }
        guard let line = lines[message.uuidString.lowercased()] else { return .unknown }
        var next = line.parent
        var seen: Set<String> = []
        while let id = next, let line = lines[id], seen.insert(id).inserted {
            if line.isSaid { return .after(id) }
            next = line.parent
        }
        return .start
    }

    /// Newest first: each line the CLI may count as a later message, its own notes about commands included.
    static func userLines(after message: UUID, in file: Data) -> [UUID] {
        var lines: [UUID] = []
        var isAfter = false
        JSONLines.forEachLine(in: file) { data in
            guard uuidKey.isIn(data), let fields = JSONFields.read(names, in: data),
                  let id = string(fields["uuid"]).flatMap(UUID.init(uuidString:)) else { return }
            if isAfter, string(fields["type"]) == "user", ClaudeHistoryReader.startsBranch(data) { lines.append(id) }
            if id == message { isAfter = true }
        }
        return lines.reversed()
    }

    private static func string(_ value: Data?) -> String? {
        value.flatMap { try? JSONDecoder().decode(String.self, from: $0) }
    }
}
