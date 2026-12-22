import Foundation
import ShuttleCore
import Testing
@testable import ShuttleUI

/// A text with "|" where the cursor is; two of them mark a selection.
struct MarkedText {
    let text: String
    let selection: NSRange

    init(_ marked: String) {
        let parts = marked.components(separatedBy: "|")
        text = parts.joined()
        selection = NSRange(location: parts[0].utf16.count, length: parts.count > 2 ? parts[1].utf16.count : 0)
    }

    var token: SlashToken? { SlashToken.at(selection, in: text) }
}

struct SlashTokenTests {
    @Test(arguments: [
        ("/re|", 0, 3, "re"),
        ("/|", 0, 1, ""),
        ("fix this /re|", 9, 3, "re"),
        ("fix\n/|", 4, 1, ""),
        ("fix\t/re|", 4, 3, "re"),
        ("a /re|view b", 2, 3, "re"),
        ("👩‍💻 é /re|", 8, 3, "re"),
        ("see /Users/chris|", 4, 12, "Users/chris"),
    ])
    func theWordAtTheCursor(marked: String, location: Int, length: Int, query: String) throws {
        let token = try #require(MarkedText(marked).token)
        #expect(token.range == NSRange(location: location, length: length))
        #expect(token.query == query)
        #expect(token.isAtStart == (location == 0))
    }

    @Test(arguments: ["fix/re|", "/re x|", "/re |", "|/re", "a |/re| b", "https://a.com/b|", "(/re|", "|", "re|"])
    func otherPlacesHaveNone(marked: String) {
        #expect(MarkedText(marked).token == nil)
    }

    @Test func aSelectionPastTheTextHasNone() {
        #expect(SlashToken.at(NSRange(location: 9, length: 0), in: "/re") == nil)
        #expect(SlashToken.at(NSRange(location: NSNotFound, length: 0), in: "/re") == nil)
    }

    // MARK: - The edit between two texts

    @Test(arguments: [
        ("a /re b", "a /review b", 5, 0, "view"),
        ("", "abc", 0, 0, "abc"),
        ("abc", "", 0, 3, ""),
        ("one two", "one 2 two", 4, 0, "2 "),
        ("😀 x", "😃 x", 0, 2, "😃"),
        ("same", "same", 4, 0, ""),
    ])
    func onlyWhatDiffersIsReplaced(old: String, new: String, location: Int, length: Int, replacement: String) {
        let edit = TextEdit(from: old, to: new)
        #expect(edit.range == NSRange(location: location, length: length))
        #expect(edit.replacement == replacement)
        #expect((old as NSString).replacingCharacters(in: edit.range, with: edit.replacement) == new)
    }

    @Test func aPlaceMovesWithTheTextBeforeIt() {
        let edit = TextEdit(from: "one two three", to: "one 2 three")
        #expect(edit.moved(0) == 0)
        #expect(edit.moved(5) == nil)
        #expect(edit.moved(8) == 6)
    }
}
