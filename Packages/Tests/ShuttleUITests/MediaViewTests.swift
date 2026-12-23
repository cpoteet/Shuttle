import AppKit
import ShuttleCore
import SwiftUI
import Testing
@testable import ShuttleUI

@MainActor @Suite struct MediaViewTests {
    /// Ten seconds of silence, so nothing ends by itself.
    static var wav: Data {
        func bytes(_ value: UInt32, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(value >> (8 * $0) & 0xFF) } }
        let length = 160_000
        let samples = [UInt8](repeating: 0, count: length)
        return Data(Array("RIFF".utf8) + bytes(UInt32(36 + length), 4) + Array("WAVEfmt ".utf8) + bytes(16, 4) + bytes(1, 2)
            + bytes(1, 2) + bytes(8_000, 4) + bytes(16_000, 4) + bytes(2, 2) + bytes(16, 2) + Array("data".utf8)
            + bytes(UInt32(length), 4) + samples)
    }

    static func withFile(_ name: String, _ data: Data, _ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shuttle-media-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: name)
        try data.write(to: file)
        try await body(file)
    }

    private static func height(_ view: some View, width: CGFloat = 640) -> CGFloat {
        NSHostingView(rootView: view.frame(width: width, alignment: .leading)).fittingSize.height
    }

    @Test func soundAndVideoHaveTheirPlaceInAReply() async throws {
        try await Self.withFile("a.wav", Self.wav) { file in
            #expect(Self.height(MarkdownView("![Play](\(file.path))")) == 66)
        }
        try await Self.withFile("a.mp4", Data("x".utf8)) { file in
            #expect(Self.height(MarkdownView("[Watch](\(file.path))")) == 366)
        }
    }

    @Test func aSentFileIsShownFromDiskElseItsCopyElseByName() async throws {
        try await Self.withFile("a.wav", Self.wav) { file in
            let copy = SavedCopy(picture: Attachment(kind: .image, name: "Image 1", mediaType: nil, fileURL: file, data: nil),
                                 isEarlier: true)
            let result = ToolResult(toolCallID: "1", isError: false, outputs: [
                .file(path: file.path, copy: copy), .file(path: "/gone/b.png", copy: copy), .file(path: "/gone/c.pdf")])
            #expect(SentFilesView.parts(of: result, in: nil)
                == [.present(file), .copy(copy, name: "b.png"), .gone(name: "c.pdf")])
            let call = ToolCall(id: "1", name: "SendUserFile", kind: .sentFiles, summary: "Six directions")
            #expect(Self.height(SentFilesView(call: call, result: result)) > 120)
        }
    }

    @Test func aMissingFileIsStillALink() {
        let height = Self.height(MarkdownView("![Play](/nowhere/a.wav)"))
        #expect(height > 10 && height < 40)
    }

    @Test func thePanelListsOutputsOnlyWhenThereAreSome() async throws {
        func panel(_ model: SessionModel) -> CGFloat {
            Self.height(OutputsSection(model: model), width: 280)
        }
        let model = SessionModel()
        #expect(panel(model) == 0)
        try await Self.withFile("a.wav", Self.wav) { file in
            model.apply(.assistantText(messageID: "1", text: "![Play](\(file.path)) https://example.com"))
            #expect(panel(model) > 80)
        }
    }
}

/// One at a time: whichever plays pauses the others.
@MainActor @Suite(.serialized) struct MediaPlaybackTests {
    @Test(arguments: [(0, "0:00"), (36.4, "0:36"), (1_204, "20:04"), (3_723, "1:02:03"), (.nan, "0:00")])
    func timesReadAsAClock(_ seconds: Double, _ text: String) {
        #expect(MediaPlayback.clock(seconds) == text)
    }

    @Test func startingOnePausesTheOther() {
        let first = MediaPlayback(file: URL(fileURLWithPath: "/nowhere/a.wav"))
        let second = MediaPlayback(file: URL(fileURLWithPath: "/nowhere/b.wav"))
        #expect(first.player == nil)
        first.play()
        #expect(first.isPlaying)
        second.play()
        #expect(!first.isPlaying && second.isPlaying)
        second.toggle()
        #expect(!second.isPlaying)
    }

    /// A video's own controls talk to its player directly.
    @Test func resumingAVideoFromItsOwnControlsPausesTheOther() async throws {
        try await MediaViewTests.withFile("a.wav", MediaViewTests.wav) { file in
            let video = MediaPlayback(file: file), sound = MediaPlayback(file: file)
            defer { video.pause(); sound.pause() }
            video.play()
            sound.play()
            #expect(!video.isPlaying)
            video.player?.play()
            let deadline = ContinuousClock.now + .seconds(2)
            while sound.isPlaying, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
            #expect(!sound.isPlaying)
        }
    }

    @Test func onlyItsOwnEndStopsIt() {
        let playback = MediaPlayback(file: URL(fileURLWithPath: "/nowhere/a.wav"))
        playback.play()
        playback.ended(nil)
        #expect(playback.isPlaying)
        playback.ended(playback.player?.currentItem)
        #expect(!playback.isPlaying)
    }

    @Test(arguments: [true, false])
    func leavingTheThreadStopsIt(isVideo: Bool) async throws {
        try await MediaViewTests.withFile("a.wav", MediaViewTests.wav) { file in
            let playback = MediaPlayback(file: file)
            let host = NSHostingView(rootView: AnyView(isVideo ? AnyView(VideoPlayer(playback, title: "a"))
                                                               : AnyView(AudioPlayer(playback, title: "a"))))
            host.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
            host.layoutSubtreeIfNeeded()
            playback.play()
            host.rootView = AnyView(Text("Another thread"))
            host.layoutSubtreeIfNeeded()
            let deadline = ContinuousClock.now + .seconds(2)
            while playback.isPlaying, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            #expect(!playback.isPlaying)
        }
    }

    @Test func filesOfOneNameSayWhichFolder() {
        let items = ["/p/web/README.md", "/p/app/README.md", "/p/a.png"].map {
            OutputItem(url: URL(fileURLWithPath: $0), title: ($0 as NSString).lastPathComponent)
        }
        #expect(items.map { OutputsSection.place(of: $0, among: items) } == ["web", "app", nil])
        let copy = URL(fileURLWithPath: "/copies/1.png")
        #expect(OutputsSection.place(of: OutputItem(url: copy, title: "a.png", isEarlier: true), among: []) == "earlier version")
        #expect(OutputsSection.place(of: OutputItem(url: copy, title: "a.png", isGone: true), among: []) == "no longer available")
    }

    @Test func aLongListIsCutWhereItSavesALine() {
        let items = (0..<9).map { OutputItem(url: URL(fileURLWithPath: "/\($0)"), title: "\($0)") }
        #expect(OutputsSection.shown(items, few: 6, showsAll: false).count == 6)
        #expect(OutputsSection.shown(Array(items.prefix(7)), few: 6, showsAll: false).count == 7)
        #expect(OutputsSection.shown(items, few: 6, showsAll: true).count == 9)
    }
}
