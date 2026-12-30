import AVFoundation
import AVKit
import ShuttleCore
import SwiftUI

// See docs/notes/implementation-notes.md#files-in-a-reply
struct LocalMediaView: View {
    enum Shown: Equatable {
        case file(URL, LocalFile.Medium)
        case copy(Attachment)
        case gone(name: String)
        case link
    }

    let title: String
    let destination: String
    @Environment(\.sessionFolders) private var folders
    @Environment(\.pictureFinder) private var pictures

    static func shown(_ destination: String, in folders: [URL], pictures: PictureFinder?) -> Shown {
        if let file = LocalFile.resolve(destination, in: folders) {
            return LocalFile.medium(of: file).map { .file(file, $0) } ?? .link
        }
        let path = destination.removingPercentEncoding ?? destination
        guard LocalFile.medium(of: URL(fileURLWithPath: path)) == .image else { return .link }
        return pictures?.find(destination).map { .copy($0) } ?? .gone(name: (path as NSString).lastPathComponent)
    }

    var body: some View {
        switch Self.shown(destination, in: folders, pictures: pictures) {
        case .file(let file, .image):
            if let image = ResultImage.onDisk(file.path(percentEncoded: false), name: name(file.lastPathComponent)) {
                LargeImage(image).id(image.id)
            }
        case .file(let file, .audio):
            AudioPlayer(file: file, title: name(file.lastPathComponent)).id(file)
        case .file(let file, .video):
            VideoPlayer(file: file, title: name(file.lastPathComponent)).id(file)
        case .copy(let copy):
            LargeImage(Attachment(id: copy.id, kind: .image, name: name(copy.name), mediaType: copy.mediaType,
                                  fileURL: copy.fileURL, data: copy.data)).id(copy.id)
        case .gone(let name):
            SentFileRow(name: self.name(name), file: nil)
        case .link:
            InlineMarkdownText(link)
        }
    }

    private func name(_ fileName: String) -> String { title.isEmpty ? fileName : title }

    private var link: AttributedString {
        var link = AttributedString(title.isEmpty ? destination : title)
        link.font = .system(size: TypeSize.reading)
        link.link = URL(string: destination) ?? URL(fileURLWithPath: destination)
        return link
    }
}

// MARK: - Audio

struct AudioPlayer: View {
    let title: String
    @State private var playback: MediaPlayback

    static let height: CGFloat = 60

    init(file: URL, title: String) {
        self.init(MediaPlayback(file: file), title: title)
    }

    init(_ playback: MediaPlayback, title: String) {
        self.title = title
        _playback = State(initialValue: playback)
    }

    var body: some View {
        // An overlay, so a tick lays out no row; see docs/notes/implementation-notes.md#following-the-thread
        Color.clear
            .frame(maxWidth: 440)
            .frame(height: Self.height)
            .overlay { controls }
            .background(ShuttleTheme.rowBackground, in: ShuttleTheme.blockShape)
            .overlay(ShuttleTheme.blockShape.strokeBorder(ShuttleTheme.hairline, lineWidth: 0.5))
            .contextMenu { FileMenu(file: playback.file) }
            .onDisappear(perform: playback.pause)
            .task { await playback.loadDuration() }
            .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)
                .receive(on: RunLoop.main)) { playback.ended($0.object) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button(action: playback.toggle) {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.symbol(14))
                    .foregroundStyle(ActivityPalette.onAccent)
                    .frame(width: 34, height: 34)
                    .background(ActivityPalette.accent, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                    .font(.system(size: TypeSize.body, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                TimelineView(.animation(minimumInterval: 0.25, paused: !playback.isPlaying)) { _ in
                    HStack(spacing: 8) {
                        Slider(value: Binding(get: { playback.position }, set: { playback.seek(to: $0) }),
                               in: 0...max(playback.duration ?? 1, 0.1))
                            .controlSize(.mini)
                            .disabled(playback.duration == nil)
                            .accessibilityLabel("Position")
                        Text(verbatim: Self.time(playback))
                            .font(.system(size: TypeSize.small).monospacedDigit())
                            .foregroundStyle(ShuttleTheme.secondaryText)
                            .fixedSize()
                    }
                }
            }
        }
        .padding(.horizontal, 12)
    }

    private static func time(_ playback: MediaPlayback) -> String {
        guard let duration = playback.duration else { return "–:––" }
        return MediaPlayback.clock(playback.position) + " / " + MediaPlayback.clock(duration)
    }
}

// MARK: - Video

/// A still until it is played, so a thread full of videos costs no more than its pictures.
struct VideoPlayer: View {
    let title: String
    @State private var playback: MediaPlayback
    @State private var still: DecodedImage?

    static let shape = CGSize(width: 16, height: 9)

    init(file: URL, title: String) {
        self.init(MediaPlayback(file: file), title: title)
    }

    init(_ playback: MediaPlayback, title: String) {
        self.title = title
        _playback = State(initialValue: playback)
    }

    var body: some View {
        Color.black
            .aspectRatio(Self.shape, contentMode: .fit)
            .overlay {
                if let player = playback.player {
                    PlayerSurface(player: player)
                } else {
                    Button(action: playback.play) { cover }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Play \(title)")
                }
            }
            .clipShape(AttachmentThumbnails.shape)
            .overlay(AttachmentThumbnails.shape.strokeBorder(ShuttleTheme.hairline, lineWidth: 1))
            .frame(maxWidth: GeneratedImageView.largest.width)
            .contextMenu { FileMenu(file: playback.file) }
            .onDisappear(perform: playback.pause)
            .task {
                await playback.loadDuration()
                if still == nil { still = await Self.still(of: playback.file) }
            }
    }

    private var cover: some View {
        ZStack {
            if let still {
                Image(decorative: still.cgImage, scale: 2).resizable().scaledToFit()
            }
            Image(systemName: "play.fill")
                .font(.symbol(22))
                .foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .background(.black.opacity(0.55), in: Circle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            HStack {
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 12)
                if let duration = playback.duration {
                    Text(verbatim: MediaPlayback.clock(duration)).monospacedDigit()
                }
            }
            .font(.system(size: TypeSize.detail, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.top, 24)
            .padding(.bottom, 10)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom))
        }
        .contentShape(Rectangle())
    }

    private static func still(of file: URL) async -> DecodedImage? {
        guard let id = ResultImage.onDisk(file.path(percentEncoded: false), name: "")?.id else { return nil }
        return await ThumbnailCache.large.image(for: id) {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1_360, height: 1_360)
            return try? await DecodedImage(cgImage: generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image)
        }
    }
}

private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = ThreadPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

/// A wheel over the video scrolls the thread.
private final class ThreadPlayerView: AVPlayerView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        NSApp.currentEvent?.type == .scrollWheel ? nil : super.hitTest(point)
    }
}

// MARK: - Menu

struct FileMenu: View {
    let file: URL

    var body: some View {
        if LocalFile.canOpen(file) {
            Button("Open") { LocalFile.open(file, opens: true) }
        }
        Button("Show in Finder") { LocalFile.open(file, opens: false) }
        Button("Copy Path") { UserMessageView.copy(file.path(percentEncoded: false)) }
    }
}
