import Foundation

/// The "/word" that ends at the cursor. Offsets are UTF-16, as the text view counts.
nonisolated struct SlashToken: Equatable {
    let range: NSRange
    let query: String

    var isAtStart: Bool { range.location == 0 }

    static func at(_ selection: NSRange, in text: String) -> SlashToken? {
        let text = text as NSString
        guard selection.length == 0, selection.location <= text.length else { return nil }
        let space = text.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards,
                                          range: NSRange(location: 0, length: selection.location))
        let start = space.location == NSNotFound ? 0 : NSMaxRange(space)
        let range = NSRange(location: start, length: selection.location - start)
        let word = text.substring(with: range)
        guard word.hasPrefix("/") else { return nil }
        return SlashToken(range: range, query: String(word.dropFirst()))
    }
}

/// The one stretch in which two texts differ.
nonisolated struct TextEdit: Equatable {
    let range: NSRange
    let replacement: String

    init(from old: String, to new: String) {
        let old = Array(old.unicodeScalars)
        let new = Array(new.unicodeScalars)
        let shorter = min(old.count, new.count)
        var prefix = 0
        while prefix < shorter, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        func length(_ scalars: ArraySlice<Unicode.Scalar>) -> Int {
            scalars.reduce(0) { $0 + UTF16.width($1) }
        }
        range = NSRange(location: length(old[..<prefix]), length: length(old[prefix..<(old.count - suffix)]))
        replacement = String(String.UnicodeScalarView(new[prefix..<(new.count - suffix)]))
    }

    /// The edit that typed over `selection`; nil when nothing was selected or something else changed.
    init?(typingOver selection: NSRange, from old: String, to new: String) {
        let old = old as NSString
        let new = new as NSString
        let end = NSMaxRange(selection)
        guard selection.length > 0, end <= old.length else { return nil }
        let length = new.length - old.length + selection.length
        guard length >= 0, new.substring(to: selection.location) == old.substring(to: selection.location),
              new.substring(from: selection.location + length) == old.substring(from: end) else { return nil }
        range = selection
        replacement = new.substring(with: NSRange(location: selection.location, length: length))
    }

    /// Where the character at `location` is after the edit; nil when the edit replaced it.
    func moved(_ location: Int) -> Int? {
        if location < range.location { return location }
        guard location >= NSMaxRange(range) else { return nil }
        return location - range.length + replacement.utf16.count
    }
}
