import AVFoundation
import Combine
import SwiftUI

/// One file that plays. It loads nothing until it is asked, and starting one pauses the other.
@Observable
final class MediaPlayback {
    private(set) var isPlaying = false
    private(set) var duration: Double?
    private(set) var player: AVPlayer?
    @ObservationIgnored let file: URL

    @ObservationIgnored private var rateChanges: AnyCancellable?

    private static weak var current: MediaPlayback?

    init(file: URL) {
        self.file = file
    }

    func loadDuration() async {
        guard duration == nil, let time = try? await AVURLAsset(url: file).load(.duration), time.isNumeric,
              time.seconds > 0 else { return }
        duration = time.seconds
    }

    var position: Double {
        guard let seconds = player?.currentTime().seconds, seconds.isFinite else { return 0 }
        return min(max(0, seconds), duration ?? seconds)
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    func play() {
        let player = loadedPlayer()
        if let duration, position >= duration - 0.05 { player.seek(to: .zero) }
        player.play()
        started()
    }

    private func started() {
        if Self.current !== self { Self.current?.pause() }
        Self.current = self
        isPlaying = true
    }

    /// A video's own controls start and stop its player without asking here.
    private func loadedPlayer() -> AVPlayer {
        if let player { return player }
        let player = AVPlayer(url: file)
        self.player = player
        rateChanges = player.publisher(for: \.rate).receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.followPlayer() }
        }
        return player
    }

    private func followPlayer() {
        let plays = (player?.rate ?? 0) > 0
        guard plays != isPlaying else { return }
        if plays { started() } else { isPlaying = false }
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func seek(to seconds: Double) {
        loadedPlayer().seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func ended(_ item: Any?) {
        guard let item = item as? AVPlayerItem, item === player?.currentItem else { return }
        isPlaying = false
    }

    /// "0:36", "20:04", "1:02:03".
    nonisolated static func clock(_ seconds: Double) -> String {
        let total = seconds.isFinite ? Int(max(0, seconds)) : 0
        let rest = String(format: "%02d", total % 60)
        return total < 3_600 ? "\(total / 60):\(rest)"
            : "\(total / 3_600):\(String(format: "%02d", total / 60 % 60)):\(rest)"
    }
}
