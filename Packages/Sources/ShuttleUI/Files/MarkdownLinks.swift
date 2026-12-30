import Foundation
import ShuttleCore

nonisolated extension MarkdownLinks {
    /// The file a line is about: one it embeds, or a video it links to with no other words around.
    static func media(onItsOwnIn line: String) -> MarkdownLink? {
        let found = matches(in: line)
        guard found.count == 1, let (link, range) = found.first, LocalFile.isReference(link.destination),
              !line[..<range.lowerBound].contains(where: \.isLetterOrNumber),
              !line[range.upperBound...].contains(where: \.isLetterOrNumber) else { return nil }
        let isVideo = LocalFile.medium(of: URL(fileURLWithPath: link.destination)) == .video
        return link.isMedia || isVideo ? link : nil
    }

    /// Markdown takes a path with spaces for no link at all, though agents write them.
    static func encodingSpaces(_ text: String) -> String {
        var result = text
        for (link, range) in matches(in: text).reversed()
        where link.destination.contains(" ") && LocalFile.isReference(link.destination) {
            result.replaceSubrange(range, with: "\(link.isMedia ? "!" : "")[\(link.title)]"
                + "(<\(link.destination.replacing(" ", with: "%20"))>)")
        }
        return result
    }
}

private extension Character {
    nonisolated var isLetterOrNumber: Bool { isLetter || isNumber }
}
