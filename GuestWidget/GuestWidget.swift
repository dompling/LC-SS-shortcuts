import SwiftUI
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

enum GuestWidgetStore {
    // Reason: the widget can only read the app group shared with the host app.
    static let groupIDs = [
        "group.com.SideStore.SideStore",
        "group.com.rileytestut.AltStore"
    ]

    static func load() -> [GuestWidgetApp] {
        for groupID in groupIDs {
            guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
                continue
            }
            let url = root.appendingPathComponent("LiveContainer/GuestWidgetApps.json")
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? JSONDecoder().decode(GuestWidgetSnapshot.self, from: data) else {
                continue
            }
            return snapshot.apps
        }
        return []
    }
}

struct GuestWidgetEntry: TimelineEntry {
    let date: Date
    let apps: [GuestWidgetApp]
}

struct GuestWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> GuestWidgetEntry {
        GuestWidgetEntry(date: Date(), apps: [])
    }

    func getSnapshot(in context: Context, completion: @escaping (GuestWidgetEntry) -> Void) {
        completion(GuestWidgetEntry(date: Date(), apps: GuestWidgetStore.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GuestWidgetEntry>) -> Void) {
        let entry = GuestWidgetEntry(date: Date(), apps: GuestWidgetStore.load())
        // The host app reloads timelines when the app list changes; this is only a safety net.
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(900))))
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
                Text(app.scope == "shared" ? "共享" : (app.scope == "builtin" ? "内置" : "私有"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

struct GuestWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: GuestWidgetEntry

    private var limit: Int {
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

    private var content: some View {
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

            if entry.apps.isEmpty {
                Spacer(minLength: 0)
                Text("打开 LiveContainer 以同步应用")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else if family == .systemSmall {
                if let first = entry.apps.first, let url = first.launchURL {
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
                ForEach(Array(entry.apps.prefix(limit))) { app in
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
            containerBackground(for: .widget) { Color(.systemBackground) }
        } else {
            background(Color(.systemBackground))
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
        .description("点一下直接启动 LiveContainer 里的应用。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct GuestWidgetBundle: WidgetBundle {
    var body: some Widget {
        GuestWidget()
    }
}
