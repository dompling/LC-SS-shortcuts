import AppIntents
import SwiftUI
import UIKit
import WidgetKit

struct GuestWidgetActionField: Codable, Hashable {
    let id: String
    let label: String
    let isRequired: Bool
    let kind: String
}

struct GuestWidgetAction: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let intentIdentifier: String
    let bundlePath: String
    let mangledTypeName: String?
    let fullyQualifiedTypeName: String?
    let openAppWhenRun: Bool
    let hasDeclaredOutput: Bool
    let fields: [GuestWidgetActionField]
}

struct GuestWidgetApp: Codable, Identifiable {
    let folder: String
    let name: String
    let scope: String
    let container: String?
    let bundleIdentifier: String?
    let actions: [GuestWidgetAction]?

    var id: String { "\(scope):\(folder)" }

    var availableActions: [GuestWidgetAction] { actions ?? [] }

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


// MARK: - Configurable "run a guest action" widget (iOS 17+)

@available(iOS 17.0, *)
struct GuestWidgetAppEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Guest 应用")
    static var defaultQuery = GuestWidgetAppQuery()

    var id: String
    var name: String

    init() {
        self.id = ""
        self.name = ""
    }

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

@available(iOS 17.0, *)
struct GuestWidgetAppQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [GuestWidgetAppEntity] {
        let apps = GuestWidgetStore.load().apps
        return identifiers.compactMap { id in
            apps.first { $0.id == id }.map { GuestWidgetAppEntity(id: $0.id, name: $0.name) }
        }
    }

    func suggestedEntities() async throws -> [GuestWidgetAppEntity] {
        GuestWidgetStore.load().apps.map { GuestWidgetAppEntity(id: $0.id, name: $0.name) }
    }

    func defaultResult() async -> GuestWidgetAppEntity? {
        try? await suggestedEntities().first
    }
}

@available(iOS 17.0, *)
struct GuestWidgetActionEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Guest 动作")
    static var defaultQuery = GuestWidgetActionQuery()

    var id: String
    var name: String
    var appName: String

    init() {
        self.id = ""
        self.name = ""
        self.appName = ""
    }

    init(id: String, name: String, appName: String) {
        self.id = id
        self.name = name
        self.appName = appName
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(appName)")
    }
}

@available(iOS 17.0, *)
struct GuestWidgetActionQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [GuestWidgetActionEntity] {
        let apps = GuestWidgetStore.load().apps
        var result: [GuestWidgetActionEntity] = []
        for app in apps {
            for action in app.availableActions where identifiers.contains(action.id) {
                result.append(GuestWidgetActionEntity(id: action.id, name: action.name, appName: app.name))
            }
        }
        return result
    }

    func suggestedEntities() async throws -> [GuestWidgetActionEntity] {
        GuestWidgetStore.load().apps.flatMap { app in
            app.availableActions.map {
                GuestWidgetActionEntity(id: $0.id, name: $0.name, appName: app.name)
            }
        }
    }

    func defaultResult() async -> GuestWidgetActionEntity? {
        try? await suggestedEntities().first
    }
}

@available(iOS 17.0, *)
struct GuestWidgetRunIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "运行 Guest 动作"
    static var description = IntentDescription("选择 Guest 应用与动作，点击小组件即可运行。")

    @Parameter(title: "应用")
    var app: GuestWidgetAppEntity?

    @Parameter(title: "动作")
    var action: GuestWidgetActionEntity?

    @Parameter(title: "参数（JSON 对象）", description: "例如 {\"message\":\"hello\"}；留空表示不传参数。")
    var parameters: String?

    init() {}
}

@available(iOS 17.0, *)
struct GuestWidgetRunEntry: TimelineEntry {
    let date: Date
    let appName: String?
    let actionName: String?
    let parameters: String?
    let launchURL: URL?
    let issue: String?
}

@available(iOS 17.0, *)
struct GuestWidgetRunProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> GuestWidgetRunEntry {
        GuestWidgetRunEntry(date: Date(), appName: "Spotify", actionName: "播放", parameters: nil, launchURL: URL(string: "livecontainer://"), issue: nil)
    }

    func snapshot(for configuration: GuestWidgetRunIntent, in context: Context) async -> GuestWidgetRunEntry {
        entry(for: configuration)
    }

    func timeline(for configuration: GuestWidgetRunIntent, in context: Context) async -> Timeline<GuestWidgetRunEntry> {
        Timeline(entries: [entry(for: configuration)], policy: .never)
    }

    private func entry(for configuration: GuestWidgetRunIntent) -> GuestWidgetRunEntry {
        let appName = configuration.app?.name
        let actionName = configuration.action?.name
        let parameters = configuration.parameters

        guard let app = configuration.app, !app.id.isEmpty else {
            return GuestWidgetRunEntry(date: Date(), appName: appName, actionName: actionName, parameters: parameters, launchURL: nil, issue: "请在小组件设置中选择应用")
        }
        guard let action = configuration.action, !action.id.isEmpty else {
            return GuestWidgetRunEntry(date: Date(), appName: appName, actionName: actionName, parameters: parameters, launchURL: nil, issue: "请在小组件设置中选择动作")
        }
        guard action.id.hasPrefix(app.id + "/") else {
            return GuestWidgetRunEntry(date: Date(), appName: appName, actionName: actionName, parameters: parameters, launchURL: nil, issue: "动作与应用不匹配，请重新选择")
        }

        var components = URLComponents()
        components.scheme = "livecontainer"
        components.host = "widget-run"
        var items = [
            URLQueryItem(name: "app", value: app.id),
            URLQueryItem(name: "action", value: action.id)
        ]
        if let parameters,
           let data = parameters.data(using: .utf8),
           !parameters.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            items.append(URLQueryItem(name: "params", value: data.base64EncodedString()))
        }
        components.queryItems = items
        return GuestWidgetRunEntry(
            date: Date(),
            appName: appName,
            actionName: actionName,
            parameters: parameters,
            launchURL: components.url,
            issue: nil
        )
    }
}

@available(iOS 17.0, *)
struct GuestWidgetRunView: View {
    let entry: GuestWidgetRunEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("Guest 动作")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }

            if let issue = entry.issue {
                Text(issue)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                Text(entry.appName ?? "未选择")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                Text(entry.actionName ?? "未选择动作")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if let parameters = entry.parameters, !parameters.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(parameters)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)

            if let url = entry.launchURL {
                Link(destination: url) {
                    Label("运行", systemImage: "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                }
            }
        }
        .padding(12)
        .widgetBackgroundCompat()
    }
}

@available(iOS 17.0, *)
struct GuestWidgetRun: Widget {
    let kind = "GuestWidgetRun"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: kind, intent: GuestWidgetRunIntent.self, provider: GuestWidgetRunProvider()) { entry in
            GuestWidgetRunView(entry: entry)
        }
        .configurationDisplayName("Guest 动作")
        .description("选择 Guest 应用与动作，点击即可运行。")
        .supportedFamilies([.systemSmall, .systemMedium])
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
        if #available(iOS 17.0, *) {
            GuestWidgetRun()
        }
    }
}
