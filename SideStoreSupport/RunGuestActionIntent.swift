import AppIntents
import Foundation

@available(iOS 17.0, *)
private enum GuestShortcuts {
    static func apps() -> [GuestShortcutCatalog.App] {
        let home = getenv("LC_HOME_PATH").map { String(cString: $0) } ?? NSHomeDirectory()
        var roots = [("private", URL(fileURLWithPath: home).appendingPathComponent("Documents/Applications"))]
        if let group = UserDefaults.lcAppGroupPath(), !group.isEmpty {
            roots.append(("shared", URL(fileURLWithPath: group).appendingPathComponent("LiveContainer/Applications")))
        }

        var apps = roots.flatMap { scope, root in
            GuestShortcutCatalog.bundleDirectories(in: root, extension: "app").compactMap {
                GuestShortcutCatalog.app(at: $0, id: "\(scope):\($0.lastPathComponent)")
            }
        }
        if let host = UserDefaults.lcMainBundle(),
           let sideStore = GuestShortcutCatalog.app(
               at: host.bundleURL.appendingPathComponent("Frameworks/SideStoreApp.framework"),
               id: GuestShortcutCatalog.sideStoreID
           ) {
            apps.insert(sideStore, at: 0)
        }
        return apps
    }

    static func isSupported(_ action: GuestShortcutCatalog.Action, in app: GuestShortcutCatalog.App) -> Bool {
        app.id == GuestShortcutCatalog.sideStoreID
            && action.id == "\(app.id)//\(GuestShortcutCatalog.refreshKey)"
    }
}

@available(iOS 17.0, *)
struct ShortcutGuestApp: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "LC App" }
    static var defaultQuery: ShortcutGuestAppQuery { ShortcutGuestAppQuery() }

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

@available(iOS 17.0, *)
struct ShortcutGuestAppQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [ShortcutGuestApp] {
        let apps = await suggestedEntities()
        return identifiers.compactMap { id in apps.first { $0.id == id } }
    }

    func suggestedEntities() async -> [ShortcutGuestApp] {
        GuestShortcuts.apps().map { ShortcutGuestApp(id: $0.id, name: $0.name) }
    }

    func entities(matching string: String) async throws -> [ShortcutGuestApp] {
        await suggestedEntities().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }
}

@available(iOS 17.0, *)
struct ShortcutGuestAction: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "LC App Action" }
    static var defaultQuery: ShortcutGuestActionQuery { ShortcutGuestActionQuery() }

    let id: String
    let name: String
    let detail: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(detail)")
    }
}

@available(iOS 17.0, *)
struct ShortcutGuestActionQuery: EntityStringQuery {
    @IntentParameterDependency<RunGuestActionIntent>(\.$app)
    var intent

    private func actions(in apps: [GuestShortcutCatalog.App]) -> [ShortcutGuestAction] {
        apps.flatMap { app in
            app.actions.map { action in
                let detail = GuestShortcuts.isSupported(action, in: app)
                    ? action.parameterGuide
                    : "\(action.parameterGuide) · Needs an execution adapter"
                return ShortcutGuestAction(id: action.id, name: action.name, detail: detail)
            }
        }
    }

    func entities(for identifiers: [String]) async throws -> [ShortcutGuestAction] {
        let currentActions = actions(in: GuestShortcuts.apps())
        return identifiers.compactMap { id in currentActions.first { $0.id == id } }
    }

    func suggestedEntities() async -> [ShortcutGuestAction] {
        guard let id = intent?.app.id else { return [] }
        return actions(in: GuestShortcuts.apps().filter { $0.id == id })
    }

    func entities(matching string: String) async throws -> [ShortcutGuestAction] {
        await suggestedEntities().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }
}

@available(iOS 17.0, *)
struct RunGuestActionIntent: AppIntent {
    static var title: LocalizedStringResource { "Run LC App Action" }
    static var description: IntentDescription {
        IntentDescription("Run a supported action in a LiveContainer app and return its result.")
    }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "App")
    var app: ShortcutGuestApp

    @Parameter(title: "Action")
    var action: ShortcutGuestAction

    @Parameter(title: "Parameters (JSON)", description: "Check the action picker for input names, types, and an example.")
    var parameters: String?

    static var parameterSummary: some ParameterSummary {
        Summary("In \(\.$app), run \(\.$action)") {
            \.$parameters
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let selectedApp = GuestShortcuts.apps().first(where: { $0.id == app.id }),
              let selectedAction = selectedApp.actions.first(where: { $0.id == action.id }) else {
            throw RunError.actionUnavailable
        }
        guard GuestShortcuts.isSupported(selectedAction, in: selectedApp) else {
            throw RunError.adapterRequired
        }
        if let parameters, !parameters.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let value = try? JSONSerialization.jsonObject(with: Data(parameters.utf8)),
                  let object = value as? [String: Any], object.isEmpty else {
                throw RunError.expectedEmptyParameters
            }
        }
        guard let appGroupPath = UserDefaults.lcAppGroupPath(), !appGroupPath.isEmpty else {
            throw RunError.sideStoreAppGroupUnavailable
        }
        do {
            try await performIntentRefresh(
                identifier: GuestShortcutCatalog.refreshKey,
                mangledTypeName: "9SideStore20RefreshAllAppsIntentV",
                intentProgress: Progress(totalUnitCount: 100)
            )
        } catch where error.localizedDescription.contains("App Group Container Inaccessible") {
            throw RunError.sideStoreAppGroupUnavailable
        }
        return .result(value: "All apps have been refreshed.")
    }

    private enum RunError: LocalizedError {
        case actionUnavailable
        case adapterRequired
        case expectedEmptyParameters
        case sideStoreAppGroupUnavailable

        var errorDescription: String? {
            switch self {
            case .actionUnavailable: return "The selected LC app or action is no longer available."
            case .adapterRequired: return "This action was discovered in the app and requires an execution adapter."
            case .expectedEmptyParameters: return "Refresh All Apps takes no parameters. Leave the field empty or enter {}."
            case .sideStoreAppGroupUnavailable:
                return "SideStore could not access its App Group. Install the LC+SideStore IPA with LiveProcess and the same App Group in the main app and extension."
            }
        }
    }
}
