import Foundation

// See docs/notes/implementation-notes.md#rewound-messages
/// Finds the lines of a session file that a rewind left behind, given every line in order.
struct ClaudeRewinds {
    private var seen: Set<String> = []
    private var following: [String: [String]] = [:]
    /// Compaction boundaries by the line they came after, which they don't name as their parent.
    private var compactions: [String: [(id: String, timestamp: String)]] = [:]
    /// What each rewind removed.
    private var cuts: [[String]] = []
    private var cutOfLine: [String: Int] = [:]

    private static let uuidKey = BytePattern(#""uuid""#)
    private static let cutKey = BytePattern(#""cutUuid""#)
    private static let names: Set<String> = ["uuid", "parentUuid", "logicalParentUuid", "isSidechain", "timestamp"]

    static func removed(in file: Data) -> Set<String> {
        var rewinds = ClaudeRewinds()
        JSONLines.forEachLine(in: file) { rewinds.read($0) }
        return Set(rewinds.cutOfLine.keys)
    }

    func hasRemoved(_ id: String) -> Bool { cutOfLine[id] != nil }

    mutating func read(_ line: Data) {
        guard Self.uuidKey.isIn(line) else { return readMarker(line) }
        guard let fields = JSONFields.read(Self.names, in: line), let id = Self.string(fields["uuid"]),
              Self.literal(fields["isSidechain"]) != "true", !seen.contains(id) else { return }
        let timestamp = Self.string(fields["timestamp"]) ?? ""
        if let parent = Self.string(fields["parentUuid"]) {
            // A boundary newer than the line belongs to the `/compact` the line begins.
            let earlier = (following[parent] ?? [])
                + (compactions[parent] ?? []).filter { $0.timestamp < timestamp }.map(\.id)
            if !earlier.isEmpty, ClaudeHistoryReader.startsBranch(line) { remove(earlier) }
            following[parent, default: []].append(id)
            follow(line, id, after: parent)
        } else {
            if Self.literal(fields["parentUuid"]) == "null", !seen.isEmpty, ClaudeHistoryReader.startsBranch(line) {
                remove(Array(seen))
            }
            if let before = Self.string(fields["logicalParentUuid"]) {
                compactions[before, default: []].append((id, timestamp))
            }
        }
        seen.insert(id)
    }

    private mutating func readMarker(_ line: Data) {
        guard Self.cutKey.isIn(line), let fields = JSONFields.read(["type", "rewound", "cutUuid"], in: line),
              Self.string(fields["type"]) == "last-prompt", Self.literal(fields["rewound"]) == "true",
              let id = Self.string(fields["cutUuid"]), seen.contains(id) else { return }
        remove([id])
    }

    /// A removed part that Claude still answers was not left behind: another CLI is at work there.
    private mutating func follow(_ line: Data, _ id: String, after parent: String) {
        guard let cut = cutOfLine[parent] else { return }
        if ClaudeHistoryReader.isReply(line) {
            cuts[cut].forEach { cutOfLine[$0] = nil }
            cuts[cut] = []
        } else {
            cuts[cut].append(id)
            cutOfLine[id] = cut
        }
    }

    private mutating func remove(_ ids: [String]) {
        var left = ids
        var cut: [String] = []
        while let next = left.popLast() {
            guard cutOfLine[next] == nil else { continue }
            cutOfLine[next] = cuts.count
            cut.append(next)
            left += (following[next] ?? []) + (compactions[next] ?? []).map(\.id)
        }
        cuts.append(cut)
    }

    private static func literal(_ value: Data?) -> String? { value.map { String(decoding: $0, as: UTF8.self) } }

    private static func string(_ value: Data?) -> String? {
        guard let value, value.count > 2, value.first == UInt8(ascii: "\"") else { return nil }
        return String(decoding: value.dropFirst().dropLast(), as: UTF8.self)
    }
}
