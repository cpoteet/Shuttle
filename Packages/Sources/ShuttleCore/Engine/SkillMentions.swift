import Foundation

public enum SkillMentions {
    public struct Mention: Equatable {
        public let name: String
        /// With its marker.
        public let range: Range<String.Index>
    }

    /// What may end the word after a name. A "/", "-" or "_" makes it a path or another name.
    private static let closing = Set(".,;:!?)]}\"'”’…—–*")

    public static func endsAName(_ character: Character) -> Bool {
        character.isWhitespace || closing.contains(character)
    }

    public static func find(in text: String, names: Set<String>, marker: Character = "/") -> [Mention] {
        text.split(whereSeparator: \.isWhitespace).compactMap { word in
            guard word.first == marker else { return nil }
            var name = word.dropFirst()
            while !names.contains(String(name)) {
                guard let last = name.last, closing.contains(last) else { return nil }
                name.removeLast()
            }
            return Mention(name: String(name), range: word.startIndex..<name.endIndex)
        }
    }
}

extension EngineCatalog {
    /// Available skills and plugin commands: the ones that work anywhere in a message.
    public var mentionableNames: Set<String> {
        Set(commands.filter { $0.isAvailable && $0.isMentionable }.map(\.name))
    }
}

extension SlashCommand {
    /// Works anywhere in a message, not only at its start.
    public var isMentionable: Bool { group == .skill || group == .plugin }
}
