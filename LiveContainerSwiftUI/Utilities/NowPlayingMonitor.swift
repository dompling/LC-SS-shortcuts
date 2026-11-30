import Foundation
import MediaPlayer
import UIKit
import WidgetKit

/// Mirrors the current now-playing session into the shared app group so the
/// widget can show what the guest app is playing.
///
/// A guest app runs inside LiveContainer's own process, so the guest's
/// `MPNowPlayingInfoCenter` updates are visible here through the public
/// MediaPlayer API. The widget extension cannot read `MPNowPlayingInfoCenter`
/// out of process, hence this snapshot.
final class NowPlayingMonitor {
    static let shared = NowPlayingMonitor()

    private static let snapshotFile = "NowPlaying.json"
    private static let artworkFile = "NowPlayingArtwork.jpg"

    private struct Snapshot: Codable {
        let title: String
        let artist: String
        let album: String
        let duration: Double
        let elapsed: Double
        let rate: Double
        let artwork: String?
        let updatedAt: TimeInterval
    }

    private var timer: Timer?
    private var lastSignature: String?

    private init() {}

    func start() {
        guard timer == nil else { return }
        refresh()
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Reads the in-process now-playing info and writes a widget snapshot when it changed.
    func refresh() {
        guard let info = MPNowPlayingInfoCenter.default().nowPlayingInfo,
              let title = info[MPMediaItemPropertyTitle] as? String,
              !title.isEmpty else {
            return
        }

        let artist = info[MPMediaItemPropertyArtist] as? String ?? ""
        let album = info[MPMediaItemPropertyAlbumTitle] as? String ?? ""
        let duration = (info[MPMediaItemPropertyPlaybackDuration] as? NSNumber)?.doubleValue ?? 0
        let elapsed = (info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? NSNumber)?.doubleValue ?? 0
        let rate = (info[MPNowPlayingInfoPropertyPlaybackRate] as? NSNumber)?.doubleValue ?? 0

        // Only rewrite the snapshot when something visible changed; the elapsed
        // second is intentionally coarse so a two-second poll writes at most once
        // per second instead of on every tick.
        let signature = "\(title)|\(artist)|\(album)|\(Int(rate.rounded()))|\(Int(elapsed))"
        guard signature != lastSignature else { return }

        guard let groupPath = LCSharedUtils.appGroupPath() else { return }
        let directory = groupPath.appendingPathComponent("LiveContainer", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else {
            return
        }

        let artworkName = writeArtwork(from: info, to: directory)
        let snapshot = Snapshot(
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            elapsed: elapsed,
            rate: rate,
            artwork: artworkName,
            updatedAt: Date().timeIntervalSince1970
        )

        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let url = directory.appendingPathComponent(Self.snapshotFile)
        guard (try? data.write(to: url, options: [.atomic])) != nil else { return }

        lastSignature = signature
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func writeArtwork(from info: [String: Any], to directory: URL) -> String? {
        guard let artwork = info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork,
              let image = artwork.image(at: CGSize(width: 600, height: 600)),
              let data = image.jpegData(compressionQuality: 0.8) else {
            return nil
        }
        let url = directory.appendingPathComponent(Self.artworkFile)
        guard (try? data.write(to: url, options: [.atomic])) != nil else { return nil }
        return Self.artworkFile
    }
}
