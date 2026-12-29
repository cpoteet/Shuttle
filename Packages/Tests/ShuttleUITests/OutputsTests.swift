import Foundation
import ShuttleCore
import Testing
@testable import ShuttleUI

@MainActor @Suite struct OutputsTests {
    /// A thread that began before `files` were made, unless it is said to be `later`.
    private static func collect(_ files: [String], later: Bool = false, after first: ThreadItem? = nil,
                                _ items: (URL) -> [ThreadItem]) throws -> (files: [String], links: [String]) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shuttle-outputs-\(UUID())",
                                                                      directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in files { try Data("x".utf8).write(to: folder.appending(path: name)) }
        let start = Date(timeIntervalSinceNow: later ? 60 : -60)
        let sent = first ?? ThreadItem.user(UserMessage(id: UUID(), text: "Go", sentAt: start))
        let outputs = OutputsCollector().collect([sent] + items(folder), folders: [folder])
        return (outputs.files.map(\.title), outputs.links.map { "\($0.title)\($0.detail ?? "") \($0.url.absoluteString)" })
    }

    private static func reply(_ id: String, _ text: String) -> ThreadItem { .assistant(id: id, text: text) }

    private static func tool(_ id: String, _ kind: ToolKind = .other, _ result: ToolResult) -> ThreadItem {
        .tool(call: ToolCall(id: id, name: "Tool", kind: kind, summary: "Tool"), result: result)
    }

    @Test func theNewestReplyIsFirstInItsOwnOrderAndEachFileOnce() throws {
        let found = try Self.collect(["a.mp4", "b.wav", "c.txt"]) { folder in
            [Self.reply("1", "[Watch](\(folder.path)/a.mp4) and ![Play](b.wav)"),
             Self.reply("2", "[Notes](c.txt), [again](a.mp4), [gone](d.mp4)")]
        }
        #expect(found.files == ["c.txt", "a.mp4", "b.wav"])
    }

    /// Agents cite source all the time; it isn't something they made for the user.
    @Test func citedSourceIsLeftOut() throws {
        let found = try Self.collect(["a.swift", "b.css", "c.json", "d.md", "e.py", "f.zip"]) { _ in
            [Self.reply("1", "[a](a.swift) [b](b.css) [c](c.json) [d](d.md:12) [e](e.py) [f](f.zip) [folder](.)")]
        }
        #expect(found.files == ["f.zip"])
    }

    /// Real threads link to CLAUDE.md and README.md only to cite them.
    @Test func aTextFileFromBeforeTheThreadIsOnlyCited() throws {
        let found = try Self.collect(["CLAUDE.md", "page.html", "report.md", "film.mp4"], later: true) { folder in
            [Self.tool("1", .edit, ToolResult(toolCallID: "1", isError: false, fileChange: FileChange(
                path: folder.path + "/report.md", isNewFile: false, hunks: []))),
             Self.reply("2", "[a](CLAUDE.md) [b](page.html) [c](report.md) [d](film.mp4)")]
        }
        #expect(found.files == ["report.md", "film.mp4"])
    }

    @Test func aSubSessionsTextFileIsListed() throws {
        let brief = ThreadItem.session(SessionLine(id: "b", kind: .brief, name: "Parent",
                                                   at: Date(timeIntervalSinceNow: -60)))
        let found = try Self.collect(["notes.md"], after: brief) { _ in [Self.reply("1", "[notes](notes.md)")] }
        #expect(found.files == ["notes.md"])
    }

    @Test func aTextFileMadeAfterTheNextMessageIsOnlyCited() throws {
        let found = try Self.collect(["notes.md"]) { _ in
            [Self.reply("1", "[notes](notes.md)"),
             .user(UserMessage(id: UUID(), text: "Next", sentAt: Date(timeIntervalSinceNow: -30)))]
        }
        #expect(found.files == [])
    }

    @Test func newDocumentsAndGeneratedImagesAreListed() throws {
        let found = try Self.collect(["report.md", "code.swift", "old.md", "made.png"]) { folder in
            func change(_ name: String, isNew: Bool) -> ToolResult {
                ToolResult(toolCallID: name, isError: false,
                           fileChange: FileChange(path: folder.path + "/" + name, isNewFile: isNew, hunks: []))
            }
            let image = Attachment(kind: .image, name: "Generated image", mediaType: nil,
                                   fileURL: folder.appending(path: "made.png"), data: nil)
            return [Self.tool("1", .edit, change("report.md", isNew: true)),
                    Self.tool("2", .edit, change("code.swift", isNew: true)),
                    Self.tool("3", .edit, change("old.md", isNew: false)),
                    Self.tool("4", .image, ToolResult(toolCallID: "4", isError: false, images: [image])),
                    Self.tool("5", .read, ToolResult(toolCallID: "5", isError: false, images: [image]))]
        }
        #expect(found.files == ["Generated image", "report.md"])
    }

    @Test func whatAToolHandsOverIsListed() throws {
        let page = try #require(URL(string: "https://example.com/page/1"))
        let found = try Self.collect(["plan.html"]) { folder in
            [Self.tool("1", .other, ToolResult(toolCallID: "1", isError: false,
                                               outputs: [.file(path: folder.path + "/plan.html"),
                                                         .page(page, title: "Mockup")])),
             Self.reply("2", "It is at https://example.com/page/1")]
        }
        #expect(found.files == ["plan.html", "Mockup"])
        #expect(found.links == [])
    }

    /// The Claude app's own temporary folders are emptied within a day.
    @Test func aSentFileThatIsGoneIsListedByItsCopyOrAsGone() throws {
        let copy = Attachment(kind: .image, name: "Image 1", mediaType: nil, fileURL: URL(fileURLWithPath: "/copies/1.png"),
                              data: nil)
        let outputs = OutputsCollector().collect([Self.tool("1", .sentFiles, ToolResult(
            toolCallID: "1", isError: false,
            outputs: [.file(path: "/gone/sheet.png", copy: SavedCopy(picture: copy, isEarlier: false)),
                      .file(path: "/gone/notes.pdf")]))], folders: [])
        #expect(outputs.files == [
            OutputItem(url: URL(fileURLWithPath: "/copies/1.png"), title: "sheet.png",
                       original: URL(fileURLWithPath: "/gone/sheet.png")),
            OutputItem(url: URL(fileURLWithPath: "/gone/notes.pdf"), title: "notes.pdf", isGone: true),
        ])
    }

    @Test func copiesAreToldApartByTheFileTheyWereSentAs() {
        func sent(_ id: String, _ path: String, copy: String, isEarlier: Bool = false) -> ThreadItem {
            let picture = Attachment(kind: .image, name: "Image 1", mediaType: nil, fileURL: URL(fileURLWithPath: copy), data: nil)
            return Self.tool(id, .sentFiles, ToolResult(toolCallID: id, isError: false, outputs: [
                .file(path: path, copy: SavedCopy(picture: picture, isEarlier: isEarlier))]))
        }
        let files = OutputsCollector().collect([
            sent("1", "/gone/a.png", copy: "/copies/1.png"), sent("2", "/gone/a.png", copy: "/copies/2.png", isEarlier: true),
            sent("3", "/gone/b.png", copy: "/copies/2.png")], folders: []).files
        #expect(files.map(\.title) == ["b.png", "a.png"])
        #expect(files.map(\.isEarlier) == [false, true])
    }

    private static func links(_ items: ThreadItem...) -> [OutputItem] {
        OutputsCollector().collect(items, folders: []).links
    }

    /// Agents often link a few words in the middle of a sentence, which say nothing on their own.
    @Test func aLinkIsNamedByWhereItGoesAndKeepsItsWords() throws {
        let links = Self.links(Self.reply("1", """
        Your $100 works with the Agent SDK, but [not `Claude Code`](https://support.example.com/en/plans/).
        See https://www.example.org too.
        """))
        #expect(links == [
            OutputItem(url: try #require(URL(string: "https://support.example.com/en/plans/")),
                       title: "support.example.com", detail: "/en/plans", hint: "not Claude Code"),
            OutputItem(url: try #require(URL(string: "https://www.example.org")), title: "example.org"),
        ])
    }

    @Test func aLinkToAPageASearchFoundHasItsTitle() throws {
        let found = try #require(URL(string: "https://www.example.com/en/monthly-credits-for-all-plans"))
        let search = Self.tool("s", .fetch, ToolResult(toolCallID: "s", isError: false,
                                                       pageTitles: [found: "Monthly credits, explained"]))
        let links = Self.links(search, Self.reply("1", "but [not this](https://example.com/en/monthly-credits-for-all-plans/#who)"))
        #expect(links.map(\.title) == ["Monthly credits, explained"])
        #expect(links.map(\.detail) == ["example.com"])
        #expect(links.map(\.hint) == ["Monthly credits, explained"])
        #expect(links.map(\.hasTitle) == [true])
    }

    @Test func aLinkNoSearchFoundIsNamedByTheWordsInItsAddress() {
        let links = Self.links(Self.reply("1", "but [not this](https://example.com/en/17154008-monthly-api-credits-for-all)"))
        #expect(links.map(\.title) == ["Monthly API credits for all"])
        #expect(links.map(\.detail) == ["example.com"])
        #expect(links.map(\.hint) == ["not this"])
        #expect(links.map(\.hasTitle) == [true])
    }

    @Test func aLinkToARandomIDIsNamedByTheAgentsWords() throws {
        let address = "https://www.example.com/sections/35ebbbe6-a636-4e4d-b1fc-fe494ff2b3f7"
        let url = try #require(URL(string: address))
        #expect(Self.links(Self.reply("1", "\(address) is [`Stripe`](\(address))")) == [
            OutputItem(url: url, title: "Stripe", detail: "example.com", hint: "Stripe", hasTitle: true),
        ])
        #expect(Self.links(Self.reply("1", address)) == [
            OutputItem(url: url, title: "example.com", detail: "/sections/35ebbbe6-a636-4e4d-b1fc-fe494ff2b3f7"),
        ])
        let search = Self.tool("s", .fetch, ToolResult(toolCallID: "s", isError: false, pageTitles: [url: "Payments"]))
        #expect(Self.links(search, Self.reply("1", "[Stripe](\(address))")).map(\.title) == ["Payments"])
    }

    @Test func aSearchAloneListsNothing() throws {
        let found = try #require(URL(string: "https://example.com/plans"))
        let search = Self.tool("s", .fetch, ToolResult(toolCallID: "s", isError: false, pageTitles: [found: "Plans"]))
        #expect(OutputsCollector().collect([search], folders: []) == Outputs())
    }

    @Test func aSearchAfterTheReplyWasReadStillNamesIt() throws {
        let collector = OutputsCollector()
        let found = try #require(URL(string: "https://example.com/plans"))
        let reply = Self.reply("1", "https://example.com/plans")
        let search = Self.tool("s", .fetch, ToolResult(toolCallID: "s", isError: false, pageTitles: [found: "Our plans"]))
        #expect(collector.collect([reply], folders: []).links.map(\.title) == ["example.com"])
        #expect(collector.collect([reply, search], folders: []).links.map(\.title) == ["Our plans"])
    }

    @Test func anAddressGivenTwiceIsListedOnceWithItsWords() {
        let links = Self.links(Self.reply("1", "https://a.example, https://b.example and [the first](https://a.example)"))
        #expect(links.map(\.title) == ["a.example", "b.example"])
        #expect(links.map(\.hint) == ["the first", nil])
    }

    @Test func webLinksInCodeAreLeftOut() throws {
        let found = try Self.collect([]) { _ in
            [Self.reply("1", """
            See **[the `docs`](https://example.com/docs)** or https://example.org/a?b=1.

            ```
            curl https://code.example/one
            ```
            Run `open https://code.example/two` or write `[x](https://code.example/three)`, then [the docs](https://example.com/docs).
            """)]
        }
        #expect(found.links == ["example.com/docs https://example.com/docs", "example.org/a?b=1 https://example.org/a?b=1"])
    }

    @Test func aBoldAddressIsCleanOfItsStars() throws {
        let found = try Self.collect([]) { _ in [Self.reply("1", "It is up: **https://example.com/page/1**")] }
        #expect(found.links == ["example.com/page/1 https://example.com/page/1"])
    }

    @Test func linksKeepTheirOrderAndBracketsStayInOne() throws {
        let found = try Self.collect([]) { _ in
            [Self.reply("1", "https://a.example then [Swift](https://en.example.org/wiki/Swift_(language)) and https://b.example")]
        }
        #expect(found.links == ["a.example https://a.example", "en.example.org/wiki/Swift_(language) https://en.example.org/wiki/Swift_(language)",
                                "b.example https://b.example"])
    }

    @Test func aCitedFileChangedByALaterReplyIsListed() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shuttle-outputs-\(UUID())",
                                                                      directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("x".utf8).write(to: folder.appending(path: "report.md"))
        let start = Date(timeIntervalSinceNow: 60)
        let collector = OutputsCollector()
        var items: [ThreadItem] = [.user(UserMessage(id: UUID(), text: "Go", sentAt: start)),
                                   Self.reply("1", "[r](report.md)")]
        #expect(collector.collect(items, folders: [folder]).files == [])
        items += [.user(UserMessage(id: UUID(), text: "Fix it", sentAt: start)),
                  Self.tool("2", .edit, ToolResult(toolCallID: "2", isError: false, fileChange: FileChange(
                      path: folder.path + "/report.md", isNewFile: false, hunks: [])))]
        #expect(collector.collect(items, folders: [folder]).files.map(\.title) == ["report.md"])
    }

    @Test func aReplyStillBeingWrittenWaits() {
        let collector = OutputsCollector()
        let reply = [Self.reply("1", "https://a.example")]
        #expect(collector.collect(reply, folders: [], isRunning: true) == Outputs())
        #expect(collector.collect(reply + [Self.reply("2", "https://b.exa")], folders: [], isRunning: true).links.count == 1)
        #expect(collector.collect(reply, folders: [], isRunning: false).links.count == 1)
    }

    @Test func aReplyThatGrowsIsReadAgain() {
        let collector = OutputsCollector()
        #expect(collector.collect([Self.reply("1", "[a](https://a.exa")], folders: []).links.count <= 1)
        #expect(collector.collect([Self.reply("1", "[a](https://a.example) [b](https://b.example)")], folders: [])
            .links.map(\.title) == ["a.example", "b.example"])
    }
}
