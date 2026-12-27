import Foundation

// See docs/notes/implementation-notes.md#search
/// What was typed, matched as the index matches it: every word, each from its start, whatever its case and accents.
public struct SearchWords: Equatable, Sendable {
    /// Each word's letters and digits; one with signs in it, such as a file's name, has several parts.
    let words: [[String]]
    /// The same as typed, for the index, which has its own way with case and accents.
    private let typed: [[String]]

    public init(_ query: String) {
        let parts = query.split(whereSeparator: \.isWhitespace).map { Self.parts(of: String($0)) }
            .filter { !$0.isEmpty }
        words = parts.map { $0.map(\.text) }
        typed = parts.map { $0.map(\.typed) }
    }

    public var isEmpty: Bool { words.isEmpty }

    /// Where the words are, by character; nil unless all are there.
    public func marks(in text: String) -> [Range<Int>]? {
        guard !isEmpty else { return nil }
        let parts = Self.parts(of: text)
        var marks: [Range<Int>] = []
        for word in words {
            let found = Self.places(of: word, in: parts)
            guard !found.isEmpty else { return nil }
            marks += found
        }
        return Self.merged(marks)
    }

    /// Where any of the words are, by character.
    func marksOfAny(in text: String) -> [Range<Int>] {
        let parts = Self.parts(of: text)
        return Self.merged(words.flatMap { Self.places(of: $0, in: parts) })
    }

    var match: String { typed.map { "\"" + $0.joined(separator: " ") + "\"*" }.joined(separator: " AND ") }

    private struct Part {
        let text: String
        let typed: String
        let place: Range<Int>

        init(_ typed: String, at place: Range<Int>) {
            text = typed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            self.typed = typed
            self.place = place
        }
    }

    private static func places(of word: [String], in parts: [Part]) -> [Range<Int>] {
        guard parts.count >= word.count else { return [] }
        return (0...(parts.count - word.count)).compactMap { start in
            let last = parts[start + word.count - 1]
            guard last.text.hasPrefix(word[word.count - 1]),
                  zip(parts[start...], word.dropLast()).allSatisfy({ $0.text == $1 }) else { return nil }
            let end = min(last.place.lowerBound + word[word.count - 1].count, last.place.upperBound)
            return parts[start].place.lowerBound..<end
        }
    }

    private static func merged(_ marks: [Range<Int>]) -> [Range<Int>] {
        marks.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { merged, mark in
            if let last = merged.last, mark.lowerBound < last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, mark.upperBound)
            } else {
                merged.append(mark)
            }
        }
    }

    private static func parts(of text: String) -> [Part] {
        var parts: [Part] = []
        var current = ""
        var start = 0
        func isPart(_ character: Character) -> Bool { character.isLetter || character.isNumber }
        for (index, character) in text.enumerated() {
            if isPart(character) {
                if current.isEmpty { start = index }
                current.append(character)
            } else if !current.isEmpty {
                parts.append(Part(current, at: start..<index))
                current = ""
            }
        }
        if !current.isEmpty { parts.append(Part(current, at: start..<(start + current.count))) }
        return parts
    }
}
