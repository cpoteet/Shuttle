import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor
struct SyntaxHighlighterTests {
    @Test func highlightsSwiftKeywords() throws {
        let highlighted = SyntaxHighlighter.highlight("let x = 1", language: "swift")
        #expect(String(highlighted.characters) == "let x = 1")
        let letRun = try #require(highlighted.runs.first { String(highlighted[$0.range].characters) == "let" })
        let xRun = try #require(highlighted.runs.first { highlighted[$0.range].characters.contains("x") })
        #expect(letRun.swiftUI.foregroundColor == SyntaxHighlighter.keywordColor)
        #expect(xRun.swiftUI.foregroundColor != SyntaxHighlighter.keywordColor)
    }

    @Test func missingLanguageLeavesTextIntact() {
        let code = "x = \"a\" # note"
        #expect(String(SyntaxHighlighter.highlight(code, language: nil).characters) == code)
    }

    @Test func streamedStringEndingInAnEscapeKeepsItsText() {
        for streamed in ["```swift\nlet s = \"abc\\", "```py\nx = 'y\\"] {
            guard case .codeBlock(let language, let code, _) = MarkdownContentView.parseBlocks(from: streamed).last else {
                Issue.record("expected an open code block")
                continue
            }
            #expect(String(SyntaxHighlighter.highlight(code, language: language).characters) == code)
        }
    }

    @Test func longCodeWithCommentsTokenizesQuickly() {
        let line = "let value = compute(input, 42) // keep the input\n"
        let code = String(repeating: line, count: 89_600 / line.count)
        let elapsed = ContinuousClock().measure { _ = SyntaxHighlighter.tokenize(code, language: "swift") }
        #expect(elapsed < .milliseconds(150))
    }
}
