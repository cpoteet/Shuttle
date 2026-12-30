import Foundation
import Testing
@testable import ShuttleCore

@Suite struct ShownPicturesTests {
    private static let project = URL(fileURLWithPath: "/Users/someone/project", isDirectory: true)

    /// `work` stands for the agent's temporary folder.
    private static func withStore(_ body: (_ store: ShownPictures, _ work: URL, _ storage: URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shuttle-shown-\(UUID())")
        let work = folder.appending(path: "work", directoryHint: .isDirectory)
        let storage = folder.appending(path: "storage", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(ShownPictures(storage: storage), work, storage)
    }

    private static func write(_ text: String, to file: URL, at date: Date = Date(timeIntervalSince1970: 1000)) throws {
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }

    private static func keep(_ text: String, in store: ShownPictures, of id: String = "s", folders: [URL] = [project]) {
        store.keep([.assistant(id: "1", text: text)], of: id, outside: folders)
        store.writtenNow()
    }

    private static func text(_ file: URL?) throws -> String? {
        try file.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }
    }

    @Test func aPictureOutlivesItsTemporaryFile() throws {
        try Self.withStore { store, work, _ in
            let file = work.appending(path: "opt a.png")
            try Self.write("one", to: file)
            Self.keep("Here:\n\n![Option A](\(file.path))", in: store)
            try FileManager.default.removeItem(at: file)

            let copy = store.copy(of: file.path, in: "s")
            #expect(try Self.text(copy) == "one")
            #expect(copy?.lastPathComponent == "opt a.png")
            #expect(store.copy(of: file.path, in: "other") == nil)
            #expect(store.copy(of: work.appending(path: "b.png").path, in: "s") == nil)
        }
    }

    @Test func everyWayToWriteThePathFindsTheCopy() throws {
        try Self.withStore { store, work, _ in
            let file = work.appending(path: "a b.png")
            try Self.write("one", to: file)
            Self.keep("[see it](<\(file.path.replacing(" ", with: "%20"))>)", in: store)
            try FileManager.default.removeItem(at: file)
            for path in [file.path, "/private" + file.path, file.absoluteString, file.path.replacing(" ", with: "%20")] {
                #expect(store.copy(of: path, in: "s") != nil, "\(path)")
            }
        }
    }

    @Test func aPictureDrawnAgainReplacesItsCopy() throws {
        try Self.withStore { store, work, _ in
            let file = work.appending(path: "a.png")
            try Self.write("one", to: file)
            Self.keep("![a](\(file.path))", in: store)
            try Self.write("two", to: file, at: Date(timeIntervalSince1970: 2000))
            Self.keep("![a](\(file.path))", in: store)
            #expect(try Self.text(store.copy(of: file.path, in: "s")) == "two")
        }
    }

    @Test func onlyPicturesInTemporaryFoldersAreCopied() throws {
        try Self.withStore { store, work, storage in
            for name in ["film.mp4", "notes.md", "a.png", "quoted.png"] { try Self.write("x", to: work.appending(path: name)) }
            try FileManager.default.createDirectory(at: work.appending(path: "folder.png"), withIntermediateDirectories: true)
            Self.keep("[f](\(work.path)/film.mp4) [n](\(work.path)/notes.md) ![g](\(work.path)/gone.png) "
                + "![d](\(work.path)/folder.png) `![q](\(work.path)/quoted.png)` ![w](https://example.com/tmp/a.png)", in: store)
            Self.keep("![own](\(work.path)/a.png)", in: store, folders: [work])
            #expect(!FileManager.default.fileExists(atPath: storage.appending(path: "Shown Pictures/s").path))
        }
    }

    @Test func aLinkedPictureIsCopiedAndNotTheLink() throws {
        try Self.withStore { store, work, _ in
            let file = work.appending(path: "a.png")
            let link = work.appending(path: "latest.png")
            try Self.write("one", to: file)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            Self.keep("![a](\(link.path))", in: store)
            try FileManager.default.removeItem(at: file)
            #expect(try Self.text(store.copy(of: link.path, in: "s")) == "one")
        }
    }

    @Test func aForkTakesWhatItShowsFromTheOriginal() throws {
        try Self.withStore { store, work, _ in
            let file = work.appending(path: "a.png")
            try Self.write("one", to: file)
            Self.keep("![a](\(file.path))", in: store)
            try FileManager.default.removeItem(at: file)
            store.keep([.assistant(id: "1", text: "![a](\(file.path))")], of: "fork", original: "s", outside: [Self.project])
            store.remove("s")
            store.writtenNow()
            #expect(store.copy(of: file.path, in: "s") == nil)
            #expect(try Self.text(store.copy(of: file.path, in: "fork")) == "one")
        }
    }

    @Test func copiesOfThreadsNobodyOpenedForLongAreRemoved() throws {
        try Self.withStore { store, work, storage in
            let file = work.appending(path: "a.png")
            try Self.write("one", to: file)
            for id in ["old", "opened"] {
                Self.keep("![a](\(file.path))", in: store, of: id)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 5000)],
                                                      ofItemAtPath: storage.appending(path: "Shown Pictures/\(id)").path)
            }
            try FileManager.default.removeItem(at: file)
            Self.keep("![a](\(file.path))", in: store, of: "opened")
            store.removeUnopened(since: Date(timeIntervalSince1970: 6000))
            store.writtenNow()
            #expect(store.copy(of: file.path, in: "old") == nil)
            #expect(store.copy(of: file.path, in: "opened") != nil)
        }
    }

    @Test(arguments: ["", "..", ".hidden", "a/b"])
    func anIDThatIsNoPlainNameHasNoFolder(_ id: String) throws {
        try Self.withStore { store, work, storage in
            let file = work.appending(path: "a.png")
            try Self.write("one", to: file)
            Self.keep("![a](\(file.path))", in: store, of: id)
            store.remove(id)
            store.writtenNow()
            #expect(store.copy(of: file.path, in: id) == nil)
            #expect(!FileManager.default.fileExists(atPath: storage.path))
        }
    }
}

@MainActor @Suite struct PictureFinderTests {
    private static func read(_ path: String, _ picture: ShuttleCore.Attachment, id: String, in model: SessionModel) {
        model.apply(.toolCall(ToolCall(id: id, name: "Read", kind: .read, summary: path, filePath: path)))
        model.apply(.toolResult(ToolResult(toolCallID: id, isError: false, images: [picture])))
    }

    private static func picture(_ bytes: String) -> ShuttleCore.Attachment {
        ShuttleCore.Attachment(kind: .image, name: "Image 1", mediaType: "image/png", fileURL: nil, data: Data(bytes.utf8))
    }

    @Test func aPictureTheAgentLookedAtStandsInForItsFile() {
        let model = SessionModel()
        Self.read("/private/tmp/mock/a.png", Self.picture("one"), id: "1", in: model)
        Self.read("/tmp/mock/a.png", Self.picture("two"), id: "2", in: model)
        #expect(PictureFinder(model: model).find("/tmp/mock/a.png")?.data == Data("two".utf8))
        #expect(PictureFinder(model: model).find("/tmp/mock/a.png")?.name == "a.png")
        #expect(PictureFinder(model: model).find("/tmp/mock/b.png") == nil)
    }

    /// Codex gives only the path of what it looked at.
    @Test func aLookWhoseOwnFileIsGoneIsNone() {
        let model = SessionModel()
        let gone = ShuttleCore.Attachment(kind: .image, name: "a.png", mediaType: nil, fileURL: URL(fileURLWithPath: "/tmp/mock/a.png"),
                              data: nil)
        Self.read("/tmp/mock/a.png", gone, id: "1", in: model)
        #expect(PictureFinder(model: model).find("/tmp/mock/a.png") == nil)
    }
}
