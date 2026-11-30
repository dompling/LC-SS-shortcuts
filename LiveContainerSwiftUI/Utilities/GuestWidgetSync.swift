import Foundation
import WidgetKit

/// Exports the visible guest app list into the shared app group so the
/// GuestWidget extension can render tappable shortcuts without reading the
/// host app's private container.
enum GuestWidgetSync {
    private struct Entry: Codable {
        let folder: String
        let name: String
        let scope: String
        let container: String?
    }

    private struct Snapshot: Codable {
        let apps: [Entry]
    }

    static func update(apps: [LCAppModel]) {
        guard let groupPath = LCSharedUtils.appGroupPath() else { return }
        let directory = groupPath.appendingPathComponent("LiveContainer", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else {
            return
        }

        let entries: [Entry] = apps.compactMap { model in
            let folder = (model.appInfo.bundlePath() as NSString).lastPathComponent
            guard !folder.isEmpty else { return nil }
            return Entry(
                folder: folder,
                name: model.displayName,
                scope: model.appInfo.isShared ? "shared" : "private",
                container: model.appInfo.dataUUID
            )
        }

        guard let data = try? JSONEncoder().encode(Snapshot(apps: entries)) else { return }
        let url = directory.appendingPathComponent("GuestWidgetApps.json")
        guard (try? data.write(to: url, options: [.atomic])) != nil else { return }
        WidgetCenter.shared.reloadAllTimelines()
    }
}
