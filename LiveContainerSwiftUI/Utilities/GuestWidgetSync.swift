import Foundation
import WidgetKit

/// Exports the visible guest app list (and its discoverable App Intents) into the
/// shared app group so the GuestWidget extension can render tappable shortcuts
/// and offer configurable "run an action" widgets without reading the host app's
/// private container.
enum GuestWidgetSync {
    private struct FieldEntry: Codable {
        let id: String
        let label: String
        let isRequired: Bool
        let kind: String
    }

    private struct ActionEntry: Codable {
        let id: String
        let name: String
        let intentIdentifier: String
        let bundlePath: String
        let mangledTypeName: String?
        let fullyQualifiedTypeName: String?
        let openAppWhenRun: Bool
        let hasDeclaredOutput: Bool
        let fields: [FieldEntry]
    }

    private struct Entry: Codable {
        let folder: String
        let name: String
        let scope: String
        let container: String?
        let bundleIdentifier: String
        let actions: [ActionEntry]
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
            guard let bundlePath = model.appInfo.bundlePath(), !bundlePath.isEmpty else { return nil }
            let folder = (bundlePath as NSString).lastPathComponent
            guard !folder.isEmpty else { return nil }
            let scope = model.appInfo.isShared ? "shared" : "private"
            let id = "\(scope):\(folder)"
            let catalog = GuestShortcutCatalog.app(at: URL(fileURLWithPath: bundlePath), id: id)
            return Entry(
                folder: folder,
                name: catalog?.name ?? model.displayName,
                scope: scope,
                container: model.appInfo.dataUUID,
                bundleIdentifier: catalog?.bundleIdentifier ?? model.bundleIdentifier,
                actions: (catalog?.actions ?? []).map { action in
                    ActionEntry(
                        id: action.id,
                        name: action.name,
                        intentIdentifier: action.intentIdentifier,
                        bundlePath: action.bundlePath,
                        mangledTypeName: action.mangledTypeName,
                        fullyQualifiedTypeName: action.fullyQualifiedTypeName,
                        openAppWhenRun: action.openAppWhenRun,
                        hasDeclaredOutput: action.hasDeclaredOutput,
                        fields: action.fields.map { field in
                            FieldEntry(
                                id: field.id,
                                label: field.label,
                                isRequired: field.isRequired,
                                kind: field.kind.description
                            )
                        }
                    )
                }
            )
        }

        guard let data = try? JSONEncoder().encode(Snapshot(apps: entries)) else { return }
        let url = directory.appendingPathComponent("GuestWidgetApps.json")
        guard (try? data.write(to: url, options: [.atomic])) != nil else { return }
        WidgetCenter.shared.reloadAllTimelines()
    }
}
