import Foundation
import Testing

/// The agents go by the names of their programs, wherever the user reads them.
@Suite struct AgentNameTests {
    @Test func theAgentsAreClaudeCodeAndCodex() throws {
        let sources = URL(fileURLWithPath: #filePath).appending(path: "../../../Sources").standardizedFileURL
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var count = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            count += 1
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
                // The company writes itself so in a server's name.
                where !line.contains("//") && !line.contains(#""openai": "OpenAI""#) {
                for literal in line.matches(of: /"[^"]*"/).map(\.output) {
                    // Another app's name is its own, also as its folder.
                    let isWrong = literal.contains(/\bOpenAI\b/) || literal
                        .replacing("Application Support/Claude/", with: "")
                        .contains(/\bClaude\b(?! (?:Code|Desktop|app)\b)/)
                    #expect(!isWrong, "\(file.lastPathComponent): \(literal)")
                }
            }
        }
        #expect(count > 150)
    }
}
