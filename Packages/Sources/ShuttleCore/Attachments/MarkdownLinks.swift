import Foundation

public struct MarkdownLink: Sendable, Equatable {
    public let isMedia: Bool
    public let title: String
    public let destination: String
}

public enum MarkdownLinks {
    /// One pair of brackets inside a path is part of it.
    private static let pattern = try? NSRegularExpression(
        pattern: #"(!?)\[((?:[^\[\]]|\[[^\[\]]*\])*)\]\((<[^<>]*>|(?:[^()<>]|\([^()<>]*\))+)\)"#)

    /// Those in a code span are left out.
    public static func matches(in text: String) -> [(link: MarkdownLink, range: Range<String.Index>)] {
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

    private static func isCode(_ range: Range<String.Index>, in text: String) -> Bool {
        !text[..<range.lowerBound].reversed().prefix { !$0.isNewline }.count { $0 == "`" }.isMultiple(of: 2)
    }
}
