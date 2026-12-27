import Foundation
import Testing
@testable import ShuttleCore

@Suite struct SearchWordsTests {
    private func found(_ query: String, _ text: String) -> [String]? {
        SearchWords(query).marks(in: text)?.map { String(Array(text)[$0]) }
    }

    @Test func everyWordMustStartAWordOfTheText() {
        #expect(found("card app", "The approval card") == ["app", "card"])
        #expect(found("roval", "The approval card") == nil)
        #expect(found("approval sheet", "The approval card") == nil)
    }

    @Test func caseAndAccentsDoNotMatter() {
        #expect(found("resume", "Mon Résumé") == ["Résumé"])
        #expect(found("ÉTÉ", "l'ete") == ["ete"])
    }

    @Test func aWordWithSignsInItIsItsPartsInARow() {
        #expect(found("session.ts", "open session.ts now") == ["session.ts"])
        #expect(found("session.ts", "ts of the session") == nil)
    }

    @Test func nothingToFindFindsNothing() {
        #expect(SearchWords("  \"*- ").isEmpty)
        #expect(found("-", "a - b") == nil)
    }

    @Test func overlappingMarksAreOne() {
        #expect(found("app approval", "approval") == ["approval"])
    }
}

@Suite struct SearchIndexTests {
    private final class Folder {
        let url = FileManager.default.temporaryDirectory.appending(path: "SearchIndexTests-\(UUID().uuidString)")
        var file: URL { url.appending(path: "search.sqlite") }

        init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    private let folder: Folder
    private let index: SearchIndex
    private let stamp = Date(timeIntervalSince1970: 1_798_400_000.123)

    init() throws {
        folder = try Folder()
        index = try SearchIndex(file: folder.file)
    }

    private func key(_ id: String) -> SearchKey { SearchKey(engine: EngineID(rawValue: "one"), sessionID: id) }

    private func say(_ texts: String..., in id: String) async throws {
        let passages = texts.enumerated().map { SearchPassage(itemID: "i\($0)", speaker: .agent, text: $1) }
        try await index.replace(key(id), stamp: stamp, passages: passages)
    }

    private func find(_ query: String) async throws -> [String] {
        try await index.find(SearchWords(query)).map(\.key.sessionID).sorted()
    }

    @Test func wordsInAnyOrderFromTheirStart() async throws {
        try await say("The approval card rises", in: "a")
        #expect(try await find("card approval") == ["a"])
        #expect(try await find("app") == ["a"])
        #expect(try await find("roval").isEmpty)
    }

    @Test func caseAndAccents() async throws {
        try await say("Mon Résumé", in: "a")
        #expect(try await find("RESUME") == ["a"])
    }

    @Test func allWordsMustBeInOneMessage() async throws {
        try await say("The approval", "The card", in: "a")
        #expect(try await find("approval card").isEmpty)
    }

    @Test func eachSessionHasItsBestMessageThenItsNewest() async throws {
        let long = "The card is mentioned once in a much longer message about many other things that take up room."
        try await say(long, "card card card", "Card", "Card", in: "a")
        try await say("A card", in: "b")
        let hits = try await index.find(SearchWords("card"))
        #expect(hits.count == 2)
        try await say("Card", "Card", in: "c")
        #expect(try await index.find(SearchWords("card")).first { $0.key == key("c") }?.itemID == "i1")
        #expect(hits.first { $0.key == key("a") }?.itemID != "i0")
    }

    @Test func aHitSaysWhoAndShowsTheWords() async throws {
        let text = String(repeating: "Before that a lot was said. ", count: 40) + "Then the approval\ncard rose. "
            + String(repeating: "After it more came. ", count: 40)
        try await index.replace(key("a"), stamp: stamp,
                                passages: [SearchPassage(itemID: "x", speaker: .session("Parent"), text: text)])
        let hit = try #require(try await index.find(SearchWords("approval card")).first)
        #expect(hit.speaker == .session("Parent") && hit.itemID == "x")
        #expect(hit.snippet.contains("approval card rose"))
        #expect(hit.snippet.count < 400 && hit.snippet.hasPrefix("…"))
        #expect(hit.marks.map { String(Array(hit.snippet)[$0]) } == ["approval", "card"])
    }

    @Test func wordsAreMarkedAlsoWhenTheSnippetHasNotAllOfThem() async throws {
        let between = String(repeating: "Something else was said here. ", count: 60)
        try await say("The approval came first. " + between + "The card came last.", in: "a")
        let hit = try #require(try await index.find(SearchWords("approval card")).first)
        #expect(hit.marks.count == 1)
    }

    @Test(arguments: ["Straße", "strasse", "Αθήνα", "ΑΘΉΝΑ", "naïve", "Øre", "İstanbul"])
    func wordsOfOtherLanguagesAreFoundAsTheyAreWritten(word: String) async throws {
        try await say("Before \(word) after", in: "a")
        #expect(try await find(word) == ["a"])
    }

    @Test func aLinksAddressShowsWhenTheWordsAreInIt() async throws {
        try await say("See [the page](https://example.com/start) for more.", in: "a")
        let hit = try #require(try await index.find(SearchWords("example")).first)
        #expect(hit.snippet == "See the page (https://example.com/start) for more.")
        #expect(hit.marks == [22..<29])
    }

    @Test func aSnippetIsPlainText() async throws {
        try await say("## Result\n\n**The card** is in [Card.swift](Sources/UI/Card.swift:12), see `body`.", in: "a")
        let hit = try #require(try await index.find(SearchWords("card")).first)
        #expect(hit.snippet == "Result The card is in Card.swift, see body.")
        #expect(hit.marks == [11..<15, 22..<26])
    }

    @Test(arguments: ["say \"hi\"", "a*b", "-x", "a:b", "x AND y", "NOT", "session.ts", "(", "^x", "NEAR(a b)", "🙂 x"])
    func signsAreTextToFind(query: String) async throws {
        try await say("say \"hi\" a*b -x a:b x AND y NOT session.ts ( ^x NEAR(a b) 🙂 x", in: "a")
        try await say("Something else", in: "b")
        #expect(try await find(query) == (query == "(" ? [] : ["a"]))
    }

    @Test(arguments: ["", "  ", "\"", "*", "🙂"]) func nothingToFind(query: String) async throws {
        try await say("a \" * 🙂", in: "a")
        #expect(try await find(query).isEmpty)
    }

    @Test func replacingAndDroppingForgetTheOldText() async throws {
        try await say("The first text", "And more", in: "a")
        try await say("Other words", in: "b")
        try await say("Something new", in: "a")
        #expect(try await find("first").isEmpty)
        #expect(try await find("more").isEmpty)
        #expect(try await find("new") == ["a"])
        try await index.drop([key("a")])
        #expect(try await find("new").isEmpty)
        #expect(try await find("other") == ["b"])
        #expect(try await index.stamps() == [key("b"): stamp])
    }

    @Test func anUnfinishedReadingHasNoStamp() async throws {
        try await index.replace(key("a"), stamp: nil, passages: [])
        #expect(try await index.stamps().isEmpty)
    }

    @Test func itIsKeptForTheNextTime() async throws {
        try await say("The approval card", in: "a")
        let again = try SearchIndex(file: folder.file)
        #expect(try await again.stamps() == [key("a"): stamp])
        #expect(try await again.find(SearchWords("card")).count == 1)
    }

    @Test func aDamagedFileIsMadeAgain() async throws {
        let other = try Folder()
        try Data(repeating: 7, count: 9_000).write(to: other.file)
        let index = try SearchIndex(file: other.file)
        #expect(try await index.stamps().isEmpty)
        try await index.replace(key("a"), stamp: stamp, passages: [])
        #expect(try await index.stamps().count == 1)
    }

    @Test func aFileOfAnotherVersionIsMadeAgain() async throws {
        let other = try Folder()
        do {
            let old = try SearchIndex(file: other.file, version: 99)
            try await old.replace(key("a"), stamp: stamp, passages: [])
        }
        #expect(try await SearchIndex(file: other.file).stamps().isEmpty)
    }

    @Test func onlyTheUserCanReadIt() async throws {
        try await say("The approval card", in: "a")
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.url.path) {
            let path = folder.url.appending(path: name).path
            #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600, "\(name)")
        }
    }

    @Test func aPlaceThatCannotBeWrittenFails() {
        #expect(throws: (any Error).self) { try SearchIndex(file: URL(fileURLWithPath: "/nonexistent/search.sqlite")) }
    }
}
