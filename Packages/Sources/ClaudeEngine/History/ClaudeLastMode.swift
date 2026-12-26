import Foundation

// See docs/notes/implementation-notes.md#the-mode-of-a-saved-claude-session
enum ClaudeLastMode {
    private struct Line: Decodable {
        let type: String?
        let isSidechain: Bool?
        let permissionMode: String?
    }

    private static let marker = Data(#""permissionMode":""#.utf8)
    private static let newline = UInt8(ascii: "\n")

    /// The mode the user's last message was sent in; the marker alone can also be text someone wrote.
    static func read(from file: Data) -> String? {
        let decoder = JSONDecoder()
        var end = file.endIndex
        while let hit = file.range(of: marker, options: .backwards, in: file.startIndex..<end) {
            let start = file[..<hit.lowerBound].lastIndex(of: newline).map { $0 + 1 } ?? file.startIndex
            let stop = file[hit.upperBound...].firstIndex(of: newline) ?? file.endIndex
            if let line = try? decoder.decode(Line.self, from: file[start..<stop]), line.type == "user",
               line.isSidechain != true, let mode = line.permissionMode {
                return mode
            }
            end = start
        }
        return nil
    }
}
