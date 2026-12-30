import Foundation
import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor @Suite struct MissingPictureTests {
    private static let gone = "/tmp/shuttle-mock/a.png"

    /// What the agent saw at `gone`, as a file of Shuttle's.
    private static func withLook(_ body: @MainActor (PictureFinder, SessionModel, URL) throws -> Void) async throws {
        try await MediaViewTests.withFile("0f3a.png", Data("x".utf8)) { file in
            let model = SessionModel()
            model.apply(.toolCall(ToolCall(id: "1", name: "Read", kind: .read, summary: "", filePath: gone)))
            model.apply(.toolResult(ToolResult(toolCallID: "1", isError: false, images: [
                ShuttleCore.Attachment(kind: .image, name: "Image 1", mediaType: "image/png", fileURL: file, data: nil)])))
            try body(PictureFinder(model: model), model, file)
        }
    }

    @Test func aReplyShowsTheFileElseWhatIsLeftOfItElseThatItIsGone() async throws {
        try await Self.withLook { pictures, _, file in
            @MainActor func shown(_ destination: String) -> LocalMediaView.Shown {
                LocalMediaView.shown(destination, in: [], pictures: pictures)
            }
            #expect(shown(file.path) == .file(file, .image))
            guard case .copy(let copy) = shown(Self.gone) else { Issue.record("no copy"); return }
            #expect(copy.fileURL == file)
            #expect(shown("/tmp/shuttle-mock/b.png") == .gone(name: "b.png"))
            #expect(shown("/tmp/shuttle-mock/my%20b.png") == .gone(name: "my b.png"))
            #expect(shown("/tmp/shuttle-mock/b.wav") == .link)
        }
    }

    @Test func aClickOnALinkOpensWhatIsLeft() async throws {
        try await Self.withLook { pictures, _, file in
            var opened: [URL] = []
            let opener = LocalFileOpener { url, _ in opened.append(url) }
            opener.pictures = pictures
            #expect(opener.handle(URL(string: Self.gone)!))
            #expect(opened == [file])
            #expect(opener.missing == nil)
            #expect(opener.handle(URL(string: "/tmp/shuttle-mock/b.png")!))
            #expect(opener.missing == "b.png")
        }
    }

    @Test func outputsListWhatIsLeftUnderItsOwnName() async throws {
        try await Self.withLook { pictures, model, file in
            model.apply(.assistantText(messageID: "1", text: "![a](\(Self.gone)) ![b](/tmp/shuttle-mock/b.png)"))
            let files = OutputsCollector().collect(model.items, folders: [], pictures: pictures).files
            #expect(files == [OutputItem(url: file, title: "a.png", original: URL(fileURLWithPath: Self.gone))])
        }
    }
}
