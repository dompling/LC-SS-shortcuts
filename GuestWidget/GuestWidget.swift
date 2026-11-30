import SwiftUI
import UIKit
import WidgetKit

struct GuestWidgetApp: Codable, Identifiable {
    let folder: String
    let name: String
    let scope: String
    let container: String?

    var id: String { "\(scope):\(folder)" }

    var launchURL: URL? {
        var components = URLComponents()
        components.scheme = "livecontainer"
        components.host = "livecontainer-launch"
        var items = [
            URLQueryItem(name: "bundle-name", value: folder),
            URLQueryItem(name: "bundle-scope", value: scope)
        ]
        if let container, !container.isEmpty {
            items.append(URLQueryItem(name: "container-folder-name", value: container))
        }
        components.queryItems = items
        return components.url
    }
}

struct GuestWidgetSnapshot: Codable {
    let apps: [GuestWidgetApp]
}

/// Mirrors `NowPlayingMonitor.Snapshot` on the host side.
struct GuestWidgetNowPlaying: Codable {
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let elapsed: Double
    let rate: Double
    let artwork: String?
    let updatedAt: TimeInterval

    var isPlaying: Bool { rate > 0.01 }
}

struct GuestWidgetContent {
    var apps: [GuestWidgetApp] = []
    var nowPlaying: GuestWidgetNowPlaying?
    var artwork: Data?
}

enum GuestWidgetStore {
    // Reason: the widget can only read the app group shared with the host app.
    private static let baseGroupIDs = [
        "group.com.SideStore.SideStore",
        "group.com.rileytestut.AltStore"
    ]

    /// Debug builds append the team identifier to both the bundle id and the app
    /// group, so the widget has to try the suffixed groups before the release ones.
    private static var groupIDs: [String] {
        var candidates: [String] = []
        if let bundleID = Bundle.main.bundleIdentifier,
           bundleID.hasPrefix("com.kdt.livecontainer.") {
            let components = bundleID.dropFirst("com.kdt.livecontainer.".count).split(separator: ".")
            if components.count > 1 {
                let team = String(components[0])
                candidates = baseGroupIDs.map { "\($0).\(team)" }
            }
        }
        return candidates + baseGroupIDs
    }

    static func load() -> GuestWidgetContent {
        for groupID in groupIDs {
            guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
                continue
            }
            let container = root.appendingPathComponent("LiveContainer", isDirectory: true)
            let apps = readApps(in: container)
            let nowPlaying = readNowPlaying(in: container)
            guard !apps.isEmpty || nowPlaying != nil else { continue }
            return GuestWidgetContent(
                apps: apps,
                nowPlaying: nowPlaying,
                artwork: readArtwork(in: container, from: nowPlaying)
            )
        }
        return GuestWidgetContent()
    }

    private static func readApps(in container: URL) -> [GuestWidgetApp] {
        let url = container.appendingPathComponent("GuestWidgetApps.json")
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(GuestWidgetSnapshot.self, from: data) else {
            return []
        }
        return snapshot.apps
    }

    private static func readNowPlaying(in container: URL) -> GuestWidgetNowPlaying? {
        let url = container.appendingPathComponent("NowPlaying.json")
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(GuestWidgetNowPlaying.self, from: data) else {
            return nil
        }
        return snapshot
    }

    private static func readArtwork(in container: URL, from nowPlaying: GuestWidgetNowPlaying?) -> Data? {
        guard let artwork = nowPlaying?.artwork, !artwork.isEmpty else { return nil }
        let url = container.appendingPathComponent((artwork as NSString).lastPathComponent)
        return try? Data(contentsOf: url)
    }
}

struct GuestWidgetEntry: TimelineEntry {
    let date: Date
    let content: GuestWidgetContent
}

struct GuestWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> GuestWidgetEntry {
        GuestWidgetEntry(date: Date(), content: GuestWidgetContent())
    }

    func getSnapshot(in context: Context, completion: @escaping (GuestWidgetEntry) -> Void) {
        completion(GuestWidgetEntry(date: Date(), content: GuestWidgetStore.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GuestWidgetEntry>) -> Void) {
        let content = GuestWidgetStore.load()
        let entry = GuestWidgetEntry(date: Date(), content: content)
        // The host reloads timelines on app-list and now-playing changes; this
        // only refreshes the elapsed time while something is playing.
        let interval: TimeInterval = content.nowPlaying?.isPlaying == true ? 120 : 900
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(interval))))
    }
}

struct GuestWidgetRow: View {
    let app: GuestWidgetApp

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.2))
                Text(String(app.name.prefix(1)))
                    .font(.system(size: 13, weight: .semibold))
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(scopeTitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var scopeTitle: String {
        switch app.scope {
        case "shared": return "共享"
        case "builtin": return "内置"
        default: return "私有"
        }
    }
}

struct GuestWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: GuestWidgetEntry

    private var appLimit: Int {
        switch family {
        case .systemSmall: return 1
        case .systemMedium: return 4
        default: return 8
        }
    }

    var body: some View {
        content
            .widgetBackgroundCompat()
    }

    @ViewBuilder
    private var content: some View {
        if let nowPlaying = entry.content.nowPlaying {
            nowPlayingLayout(nowPlaying)
        } else {
            appListLayout
        }
    }

    // MARK: - Now playing

    @ViewBuilder
    private func nowPlayingLayout(_ nowPlaying: GuestWidgetNowPlaying) -> some View {
        switch family {
        case .systemSmall:
            smallNowPlaying(nowPlaying)
        case .systemMedium:
            mediumNowPlaying(nowPlaying)
        default:
            largeNowPlaying(nowPlaying)
        }
    }

    private func smallNowPlaying(_ nowPlaying: GuestWidgetNowPlaying) -> some View {
        ZStack(alignment: .bottomLeading) {
            artworkFill
            LinearGradient(
                colors: [.clear, .black.opacity(0.78)],
                startPoint: .center,
                endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(nowPlaying.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(nowPlaying.artist)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            .padding(10)
            .padding(.trailing, 34)
        }
        .overlay(alignment: .bottomTrailing) {
            playbackControls(fontSize: 12, compact: true)
                .foregroundStyle(.white)
                .padding(8)
        }
        .widgetURL(URL(string: "livecontainer://"))
    }

    private func mediumNowPlaying(_ nowPlaying: GuestWidgetNowPlaying) -> some View {
        HStack(spacing: 10) {
            artworkSquare(size: 88, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text("正在播放")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(nowPlaying.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(nowPlaying.artist.isEmpty ? nowPlaying.album : nowPlaying.artist)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                playbackControls(fontSize: 14)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .widgetURL(URL(string: "livecontainer://"))
    }

    private func largeNowPlaying(_ nowPlaying: GuestWidgetNowPlaying) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "waveform")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("正在播放")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }

            HStack(spacing: 12) {
                artworkSquare(size: 108, cornerRadius: 12)
                VStack(alignment: .leading, spacing: 3) {
                    Text(nowPlaying.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(2)
                    Text(nowPlaying.artist)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !nowPlaying.album.isEmpty {
                        Text(nowPlaying.album)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    playbackControls(fontSize: 16)
                }
                Spacer(minLength: 0)
            }

            if !entry.content.apps.isEmpty {
                Divider()
                ForEach(Array(entry.content.apps.prefix(4))) { app in
                    if let url = app.launchURL {
                        Link(destination: url) { GuestWidgetRow(app: app) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    @ViewBuilder
    private func playbackControls(fontSize: CGFloat, compact: Bool = false) -> some View {
        if #available(iOS 17.0, *) {
            HStack(spacing: compact ? 8 : 16) {
                if !compact {
                    Button(intent: GuestWidgetPreviousTrackIntent()) {
                        Image(systemName: "backward.fill")
                    }
                    .buttonStyle(.plain)
                }
                Button(intent: GuestWidgetTogglePlaybackIntent()) {
                    Image(systemName: entry.content.nowPlaying?.isPlaying == true ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.plain)
                Button(intent: GuestWidgetNextTrackIntent()) {
                    Image(systemName: "forward.fill")
                }
                .buttonStyle(.plain)
            }
            .font(.system(size: fontSize, weight: .semibold))
        }
    }

    @ViewBuilder
    private var artworkFill: some View {
        if let data = entry.content.artwork, let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            LinearGradient(
                colors: [Color.accentColor.opacity(0.55), Color.accentColor.opacity(0.2)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
    }

    @ViewBuilder
    private func artworkSquare(size: CGFloat, cornerRadius: CGFloat) -> some View {
        Group {
            if let data = entry.content.artwork, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(Color.secondary.opacity(0.18))
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    // MARK: - App list

    private var appListLayout: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("Guest Apps")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }

            if entry.content.apps.isEmpty {
                Spacer(minLength: 0)
                Text("打开 LiveContainer 以同步应用")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else if family == .systemSmall {
                if let first = entry.content.apps.first, let url = first.launchURL {
                    Link(destination: url) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(first.name)
                                .font(.system(size: 15, weight: .semibold))
                                .lineLimit(2)
                            Text(first.scope == "shared" ? "共享" : "私有")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                ForEach(Array(entry.content.apps.prefix(appLimit))) { app in
                    if let url = app.launchURL {
                        Link(destination: url) { GuestWidgetRow(app: app) }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
    }
}

private extension View {
    @ViewBuilder
    func widgetBackgroundCompat() -> some View {
        if #available(iOSApplicationExtension 17.0, *) {
            containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        } else {
            background(Color(uiColor: .systemBackground))
        }
    }
}

struct GuestWidget: Widget {
    let kind = "GuestWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: GuestWidgetProvider()) { entry in
            GuestWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Guest Apps")
        .description("快捷启动 Guest 应用，并镜像当前正在播放的内容。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct GuestWidgetBundle: WidgetBundle {
    var body: some Widget {
        GuestWidget()
    }
}
