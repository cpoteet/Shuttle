import AppKit
import Foundation
import Testing
@testable import ShuttleUI

@MainActor @Suite struct LocalFileTests {
    private static func withFiles(_ names: [String], _ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shuttle-files-\(UUID())",
                                                                      directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in names {
            let file = folder.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
        try body(folder)
    }

    @Test func aFileIsFoundInTheFirstFolderThatHasIt() throws {
        try Self.withFiles(["now/both.md", "before/both.md", "before/old.md"]) { folder in
            let folders = ["now", "before"].map { folder.appending(path: $0, directoryHint: .isDirectory) }
            func found(_ name: String) -> String? {
                LocalFile.resolve(name, in: folders)?.deletingLastPathComponent().lastPathComponent
            }
            #expect(found("both.md") == "now")
            #expect(found("old.md") == "before")
            #expect(found("none.md") == nil)
        }
    }

    @Test func aPathIsFoundAsAgentsWriteIt() throws {
        try Self.withFiles(["a.mp4", "My Film (1).mp4", "src/foo.swift", "100%.txt"]) { folder in
            func found(_ destination: String) -> String? {
                LocalFile.resolve(destination, in: [folder])
                    .map { String($0.path.dropFirst(folder.path.count + 1)) }
            }
            #expect(found(folder.path + "/a.mp4") == "a.mp4")
            #expect(found("a.mp4") == "a.mp4")
            #expect(found(folder.appending(path: "a.mp4").absoluteString) == "a.mp4")
            #expect(found("My%20Film%20(1).mp4") == "My Film (1).mp4")
            #expect(found("My Film (1).mp4") == "My Film (1).mp4")
            #expect(found("src/foo.swift:12") == "src/foo.swift")
            #expect(found("src/foo.swift:12:3") == "src/foo.swift")
            #expect(found("src/foo.swift#L12-L20") == "src/foo.swift")
            #expect(found("100%.txt") == "100%.txt")
            #expect(found("gone.mp4") == nil)
            #expect(found("https://example.com/a.mp4") == nil)
        }
    }

    @Test func aLineIsToldFromAFile() {
        #expect(LocalFile.namesALine("src/foo.swift:12"))
        #expect(LocalFile.namesALine("foo.md#L3"))
        #expect(!LocalFile.namesALine("/a/b.mp4"))
    }

    @Test(arguments: [("a.png", LocalFile.Medium.image), ("a.wav", .audio), ("a.mp3", .audio), ("a.mp4", .video),
                      ("a.mov", .video)])
    func whatPlaysIsKnownByItsType(_ name: String, _ medium: LocalFile.Medium) {
        #expect(LocalFile.medium(of: URL(fileURLWithPath: "/p/" + name)) == medium)
    }

    /// A playlist would fetch whatever it lists as soon as the reply shows.
    @Test(arguments: ["a.m3u8", "a.m3u", "a.ts", "a.svg", "a.pdf", "a.swift", "a"])
    func theRestDoesNotPlay(_ name: String) {
        #expect(LocalFile.medium(of: URL(fileURLWithPath: "/p/" + name)) == nil)
    }

    @Test func onlyWhatCannotRunIsOpened() throws {
        let opened = ["a.mp4", "a.png", "a.pdf", "a.txt", "a.md", "a.html", "a.docx", "a.swift", "a.ts", "a.csv"]
        let shown = ["a.sh", "a.command", "a.py", "a.js", "a.webloc", "a.terminal", "a.mobileconfig", "a.dmg", "a.pkg",
                     "a.jar", "a", "a.scpt"]
        try Self.withFiles(opened + shown + ["Tool.app/Contents/Info.plist"]) { folder in
            #expect(opened.filter { !LocalFile.canOpen(folder.appending(path: $0)) } == [])
            #expect(shown.filter { LocalFile.canOpen(folder.appending(path: $0)) } == [])
            #expect(LocalFile.canOpen(folder))
            #expect(!LocalFile.canOpen(folder.appending(path: "Tool.app")))
        }
    }

    @Test func aDisguisedProgramIsNotOpened() throws {
        try Self.withFiles(["run.command", "notes.txt"]) { folder in
            let link = folder.appending(path: "photo.png")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appending(path: "run.command"))
            #expect(!LocalFile.canOpen(link))
            let alias = folder.appending(path: "report.txt")
            try URL.writeBookmarkData(folder.appending(path: "run.command")
                .bookmarkData(options: .suitableForBookmarkFile), to: alias)
            #expect(!LocalFile.canOpen(alias))
            let notes = folder.appending(path: "notes.txt")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: notes.path)
            #expect(!LocalFile.canOpen(notes))
        }
    }

    @Test func aClickOpensShowsOrSaysWhatIsMissing() throws {
        try Self.withFiles(["a.mp4", "run.sh"]) { folder in
            var done: [String] = []
            let opener = LocalFileOpener { done.append(($1 ? "open " : "show ") + $0.lastPathComponent) }
            opener.folders = [folder]
            #expect(opener.handle(URL(string: "a.mp4")!))
            #expect(opener.handle(folder.appending(path: "run.sh")))
            #expect(done == ["open a.mp4", "show run.sh"])
            #expect(opener.missing == nil)
            #expect(opener.handle(URL(string: "gone/b.mp4")!))
            #expect(opener.missing == "b.mp4")
            #expect(!opener.handle(URL(string: "https://example.com")!))
            #expect(done.count == 2)
        }
    }
}

@MainActor @Suite struct MediaMarkdownTests {
    private static func blocks(_ text: String) -> [MarkdownBlock] { MarkdownContentView.parseBlocks(from: text) }

    @Test func aPictureOrSoundOnItsOwnLineIsMedia() {
        #expect(Self.blocks("![Play it](/a/b.wav)") == [.media(title: "Play it", destination: "/a/b.wav")])
        #expect(Self.blocks("Before\n![x](</a b/c.png>)\nAfter")
            == [.text("Before"), .media(title: "x", destination: "/a b/c.png"), .text("After")])
        #expect(Self.blocks("![x]( /a/b.png )") == [.media(title: "x", destination: "/a/b.png")])
        #expect(Self.blocks("![x](/a b/c (1).png)") == [.media(title: "x", destination: "/a b/c (1).png")])
    }

    /// As Codex wrote them on 2026-12-23.
    @Test(arguments: ["🎬 **[Watch it](/a/b.mp4)**", "## [▶ Watch it](/a/b.mp4)", "[Watch it](/a/b.mp4)"])
    func aVideosOwnLineIsMedia(_ line: String) {
        guard case .media(let title, "/a/b.mp4")? = Self.blocks(line).first else {
            Issue.record("not media: \(Self.blocks(line))")
            return
        }
        #expect(title.hasSuffix("Watch it"))
    }

    @Test(arguments: ["[MP3](/a/b.mp3) · [WAV](/a/b.wav)", "See [the film](/a/b.mp4)", "- [Film](/a/b.mp4)",
                      "[Report](/a/b.pdf)", "![remote](https://example.com/a.png)", "[a](/a.mp4) [b](/b.mp4)"])
    func theRestStaysText(_ line: String) {
        #expect(!Self.blocks(line).contains { if case .media = $0 { true } else { false } })
    }

    /// Loading it would tell a server what the thread holds.
    @Test func aRemotePictureIsALinkAndNothingIsLoaded() {
        let value = parseInlineMarkdown("![chart](https://example.com/a.png?q=secret)")
        #expect(String(value.characters) == "chart")
        #expect(value.runs.compactMap { $0.link?.host } == ["example.com"])
    }

    @Test func aLinkWithSpacesInItsPathIsALink() {
        let value = parseInlineMarkdown("[film](/Users/a b/my film.mp4) and `[x](/a b)`")
        #expect(String(value.characters) == "film and [x](/a b)")
        #expect(value.runs.compactMap { $0.link?.absoluteString } == ["/Users/a%20b/my%20film.mp4"])
    }

    @Test func mediaKeepsItsPlaceWhileTheReplyStreams() {
        let text = "Here:\n\n![Play](/a/b.wav)\n\nMore text\n\n[Film](/a/b.mp4)\n\nEnd"
        let parser = StreamingMarkdownParser()
        for end in text.indices {
            let part = String(text[...end])
            #expect(parser.groups(for: part) == MarkdownContentView.buildRenderGroups(for: part))
        }
    }
}
