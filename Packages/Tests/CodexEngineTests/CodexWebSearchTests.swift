import Foundation
import ShuttleCore
import Testing
@testable import CodexEngine

/// Shapes from Codex 0.180.0.
@Suite struct CodexWebSearchTests {
    private static func titles(_ item: JSONValue) throws -> [URL: String] {
        try #require(CodexItems.results(item).first).pageTitles
    }

    @Test func aWebSearchNamesThePagesItFound() throws {
        let page = try #require(URL(string: "https://www.example.org/install/windows/"))
        #expect(try Self.titles([
            "id": "exec-1", "type": "webSearch", "query": "install", "action": ["type": "search", "query": "install"],
            "results": [["type": "text_result", "ref_id": "turn0search0", "domain": "www.example.org",
                         "title": "Install on Windows", "snippet": "…", "url": "https://www.example.org/install/windows/"],
                        ["type": "another_result"]],
        ]) == [page: "Install on Windows"])
    }

    @Test func aWebSearchWithoutResultsNamesNone() throws {
        #expect(try Self.titles(["id": "exec-1", "type": "webSearch", "query": "install"]) == [:])
        #expect(try Self.titles(["id": "exec-1", "type": "webSearch", "query": "install", "results": .null]) == [:])
    }
}
