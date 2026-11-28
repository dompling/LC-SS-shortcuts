import AppIntents
import Foundation

enum GuestShortcutOptions {
    static func apps() -> [GuestShortcutCatalog.App] {
        let group = LCSharedUtils.appGroupID()
        let fm = FileManager.default
        var apps: [GuestShortcutCatalog.App] = []
        func addApps(in root: URL, scope: String) {
            for url in GuestShortcutCatalog.bundleDirectories(in: root, extension: "app") {
                if let app = GuestShortcutCatalog.app(at: url, id: "\(scope):\(url.lastPathComponent)") {
                    apps.append(app)
                }
            }
        }
        if let group, let shared = fm.containerURL(forSecurityApplicationGroupIdentifier: group) {
            addApps(in: shared.appendingPathComponent("LiveContainer/Applications"), scope: "shared")
        }
        if let group, let bookmark = UserDefaults(suiteName: group)?.data(forKey: "LCLaunchExtensionPrivateDocBookmark") {
            var stale = false
            if let docs = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
               docs.startAccessingSecurityScopedResource() {
                defer { docs.stopAccessingSecurityScopedResource() }
                addApps(in: docs.appendingPathComponent("Applications"), scope: "private")
            }
        }
        let host = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        if let store = GuestShortcutCatalog.app(at: host.appendingPathComponent("Frameworks/SideStoreApp.framework"), id: "builtin:SideStore") {
            apps.append(store)
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

@available(iOS 17.0, *)
struct GuestAppOption: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "应用"
    static let defaultQuery = GuestAppQuery()
    let id: String
    let name: String
    var displayRepresentation: DisplayRepresentation { .init(title: "\(name)") }
}

@available(iOS 17.0, *)
struct GuestAppQuery: EntityQuery {
    func suggestedEntities() async throws -> [GuestAppOption] {
        GuestShortcutOptions.apps().map { GuestAppOption(id: $0.id, name: $0.name) }
    }
    func entities(for identifiers: [String]) async throws -> [GuestAppOption] {
        try await suggestedEntities().filter { identifiers.contains($0.id) }
    }
}

@available(iOS 17.0, *)
struct GuestActionOption: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "动作"
    static let defaultQuery = GuestActionQuery()
    let id: String
    let name: String
    let detail: String
    var displayRepresentation: DisplayRepresentation { .init(title: "\(name)", subtitle: "\(detail)") }
}

@available(iOS 17.0, *)
struct GuestActionQuery: EntityQuery {
    @IntentParameterDependency<PrepareGuestArgumentsIntent>(\.$app) var selection
    private func actions(_ apps: [GuestShortcutCatalog.App]) -> [GuestActionOption] {
        apps.flatMap { $0.actions.map { GuestActionOption(id: $0.id, name: $0.name, detail: $0.parameterGuide) } }
    }
    func suggestedEntities() async throws -> [GuestActionOption] {
        guard let app = selection?.app else { return [] }
        return actions(GuestShortcutOptions.apps().filter { $0.id == app.id })
    }
    func entities(for identifiers: [String]) async throws -> [GuestActionOption] {
        actions(GuestShortcutOptions.apps()).filter { identifiers.contains($0.id) }
    }
}

@available(iOS 17.0, *)
struct GuestFieldOption: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "动作参数"
    static let defaultQuery = GuestFieldQuery()
    let id: String
    let name: String
    let detail: String
    init(action: GuestShortcutCatalog.Action, field: GuestShortcutField) {
        id = action.id + "/" + field.id
        name = field.label
        detail = "\(field.kind.description) · \(field.id)"
    }
    var displayRepresentation: DisplayRepresentation { .init(title: "\(name)", subtitle: "\(detail)") }
}

@available(iOS 17.0, *)
struct GuestFieldQuery: EntityQuery {
    @IntentParameterDependency<PrepareGuestArgumentsIntent>(\.$action) var selection
    private func fields(of action: GuestShortcutCatalog.Action) -> [GuestFieldOption] {
        action.fields.compactMap { field in
            if case .unavailable = field.kind { return nil }
            return GuestFieldOption(action: action, field: field)
        }
    }
    func suggestedEntities() async throws -> [GuestFieldOption] {
        guard let id = selection?.action.id else { return [] }
        return GuestShortcutOptions.apps().flatMap(\.actions).filter { $0.id == id }.flatMap(fields)
    }
    func entities(for identifiers: [String]) async throws -> [GuestFieldOption] {
        GuestShortcutOptions.apps().flatMap(\.actions).flatMap(fields).filter { identifiers.contains($0.id) }
    }
}
