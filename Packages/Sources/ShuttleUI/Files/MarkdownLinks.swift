import Foundation

nonisolated struct MarkdownLink: Equatable {
    let isMedia: Bool
    let title: String
    let destination: String
}

nonisolated enum MarkdownLinks {
    /// One pair of brackets inside a path is part of it.
    private static let pattern = try? NSRegularExpression(
        pattern: #"(!?)\[((?:[^\[\]]|\[[^\[\]]*\])*)\]\((<[^<>]*>|(?:[^()<>]|\([^()<>]*\))+)\)"#)

    /// Those in a code span are left out.
    static func matches(in text: String) -> [(link: MarkdownLink, range: Range<String.Index>)] {
        guard text.contains("](") else { return [] }
        return (pattern?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []).compactMap { match in
            guard let range = Range(match.range, in: text), let bang = Range(match.range(at: 1), in: text),
                  let title = Range(match.range(at: 2), in: text),
                  let destination = Range(match.range(at: 3), in: text), !isCode(range, in: text) else { return nil }
            return (MarkdownLink(isMedia: !text[bang].isEmpty, title: String(text[title]),
                                 destination: cleaned(text[destination])), range)
        }
    }

    /// Without `<…>`, stray backticks and a `"title"`.
    private static func cleaned(_ destination: Substring) -> String {
        destination.replacing(/^<|>$|`/, with: "").replacing(/\s+"[^"]*"$/, with: "")
            .trimmingCharacters(in: .whitespaces)
    }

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

    private static func isCode(_ range: Range<String.Index>, in text: String) -> Bool {
        !text[..<range.lowerBound].reversed().prefix { !$0.isNewline }.count { $0 == "`" }.isMultiple(of: 2)
    }
}

private extension Character {
    nonisolated var isLetterOrNumber: Bool { isLetter || isNumber }
}
