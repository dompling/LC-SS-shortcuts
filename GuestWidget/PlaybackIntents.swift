import AppIntents
import CoreFoundation
import Darwin
import Foundation

/// Controls the system now-playing session through MediaRemote.
///
/// The guest app (for example Spotify) runs inside LiveContainer's process, so
/// the system's now-playing target already belongs to that guest app. Sending
/// playback commands through MediaRemote therefore controls the guest without
/// needing any private hook into the guest itself.
///
/// MediaRemote is a private framework. LiveContainer ships outside the App
/// Store, so the symbol is resolved lazily with `dlsym` to keep the app
/// launchable if the framework or symbol ever disappears.
enum GuestWidgetPlayback {
    private static let frameworkPath = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"

    // MRMediaRemoteCommand values.
    private static let playCommand: Int32 = 0
    private static let pauseCommand: Int32 = 1
    private static let togglePlayPauseCommand: Int32 = 2
    private static let nextTrackCommand: Int32 = 4
    private static let previousTrackCommand: Int32 = 5

    @discardableResult
    private static func send(_ command: Int32) -> Bool {
        guard let handle = dlopen(frameworkPath, RTLD_NOW),
              let symbol = dlsym(handle, "MRMediaRemoteSendCommand") else {
            return false
        }
        typealias SendCommand = @convention(c) (Int32, CFDictionary?) -> Void
        let sendCommand = unsafeBitCast(symbol, to: SendCommand.self)
        sendCommand(command, nil)
        return true
    }

    static func togglePlayPause() {
        send(togglePlayPauseCommand)
    }

    static func nextTrack() {
        send(nextTrackCommand)
    }

    static func previousTrack() {
        send(previousTrackCommand)
    }
}

@available(iOS 16.0, *)
struct GuestWidgetTogglePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "播放或暂停"
    static let description = IntentDescription("切换 LiveContainer 中正在播放的应用。")

    func perform() async throws -> some IntentResult {
        GuestWidgetPlayback.togglePlayPause()
        return .result()
    }
}

@available(iOS 16.0, *)
struct GuestWidgetNextTrackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "下一首"
    static let description = IntentDescription("播放 LiveContainer 中当前应用下一首。")

    func perform() async throws -> some IntentResult {
        GuestWidgetPlayback.nextTrack()
        return .result()
    }
}

@available(iOS 16.0, *)
struct GuestWidgetPreviousTrackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "上一首"
    static let description = IntentDescription("播放 LiveContainer 中当前应用上一首。")

    func perform() async throws -> some IntentResult {
        GuestWidgetPlayback.previousTrack()
        return .result()
    }
}
