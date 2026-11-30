import AppIntents
import Foundation

enum GuestShortcutOptions {
    static func apps() -> [GuestShortcutCatalog.App] {
        let group = LCSharedUtils.appGroupID()
        let fm = FileManager.default
        var discovered: [GuestShortcutCatalog.App] = []

        func addApps(in root: URL, scope: String) {
            for url in GuestShortcutCatalog.bundleDirectories(in: root, extension: "app") {
                if let app = GuestShortcutCatalog.app(at: url, id: "\(scope):\(url.lastPathComponent)") {
                    discovered.append(app)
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
        if let store = GuestShortcutCatalog.app(
            at: host.appendingPathComponent("Frameworks/SideStoreApp.framework"),
            id: GuestShortcutCatalog.sideStoreAppID
        ) {
            discovered.append(store)
        }

        var result = discovered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        result.append(GuestShortcutCatalog.builtinTestApp())
        return result
    }

    static func app(withID appID: String) -> GuestShortcutCatalog.App? {
        apps().first { $0.id == appID }
    }

    static func action(appID: String, actionID: String) -> GuestShortcutCatalog.Action? {
        app(withID: appID)?.actions.first { $0.id == actionID }
    }

    static func action(withID actionID: String) -> GuestShortcutCatalog.Action? {
        apps().lazy.flatMap(\.actions).first { $0.id == actionID }
    }

    @available(iOS 17.0, *)
    static func appOptions() -> [GuestAppOption] {
        apps().map { GuestAppOption(id: $0.id, name: $0.name) }
    }

    @available(iOS 17.0, *)
    static func actions(forAppID appID: String?) -> [GuestActionOption] {
        let sourceApps = appID.map { id in apps().filter { $0.id == id } } ?? apps()
        return sourceApps.flatMap { app in
            app.actions.map { GuestActionOption(id: $0.id, name: $0.name, detail: $0.parameterGuide) }
        }
    }

    @available(iOS 17.0, *)
    static func fields(forActionID actionID: String?) -> [GuestFieldOption] {
        let actions: [GuestShortcutCatalog.Action]
        if let actionID {
            actions = action(withID: actionID).map { [$0] } ?? []
        } else {
            actions = apps().flatMap(\.actions)
        }
        return actions.flatMap { currentAction in
            currentAction.fields.compactMap { field in
                guard field.kind.isEditable else { return nil }
                return GuestFieldOption(action: currentAction, field: field)
            }
        }
    }

    @available(iOS 17.0, *)
    static func choices(forFieldID fieldID: String?) -> [GuestChoiceOption] {
        let targetFields: [GuestFieldOption]
        if let fieldID {
            targetFields = fields(forActionID: nil).filter { $0.id == fieldID }
        } else {
            targetFields = fields(forActionID: nil)
        }
        return targetFields.flatMap { fieldOption -> [GuestChoiceOption] in
            guard let chosenAction = action(withID: fieldOption.actionID),
                  let rawField = chosenAction.fields.first(where: { $0.id == fieldOption.fieldKey }) else {
                return []
            }
            return rawField.kind.choices.map { choice in
                GuestChoiceOption(fieldID: fieldOption.id, choice: choice)
            }
        }
    }
}

// MARK: - Entities & Default Queries

@available(iOS 17.0, *)
struct GuestAppOption: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "应用"
    static let defaultQuery = GuestAppQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        .init(title: "\(name)")
    }
}

@available(iOS 17.0, *)
struct GuestAppQuery: EntityStringQuery {
    func suggestedEntities() async throws -> [GuestAppOption] {
        GuestShortcutOptions.appOptions()
    }

    func entities(for identifiers: [String]) async throws -> [GuestAppOption] {
        let all = GuestShortcutOptions.appOptions()
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [GuestAppOption] {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return GuestShortcutOptions.appOptions() }
        return GuestShortcutOptions.appOptions().filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) || $0.id.localizedCaseInsensitiveContains(trimmed)
        }
    }
}

@available(iOS 17.0, *)
struct GuestActionOption: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "动作"
    static let defaultQuery = DefaultGuestActionQuery()

    let id: String
    let name: String
    let detail: String

    var displayRepresentation: DisplayRepresentation {
        .init(title: "\(name)", subtitle: "\(detail)")
    }
}

@available(iOS 17.0, *)
struct DefaultGuestActionQuery: EntityStringQuery {
    func suggestedEntities() async throws -> [GuestActionOption] {
        GuestShortcutOptions.actions(forAppID: nil)
    }

    func entities(for identifiers: [String]) async throws -> [GuestActionOption] {
        let all = GuestShortcutOptions.actions(forAppID: nil)
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [GuestActionOption] {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return GuestShortcutOptions.actions(forAppID: nil) }
        return GuestShortcutOptions.actions(forAppID: nil).filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) || $0.detail.localizedCaseInsensitiveContains(trimmed)
        }
    }
}

@available(iOS 17.0, *)
struct GuestFieldOption: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "动作参数"
    static let defaultQuery = DefaultGuestFieldQuery()

    let id: String
    let actionID: String
    let fieldKey: String
    let name: String
    let detail: String

    init(action: GuestShortcutCatalog.Action, field: GuestShortcutField) {
        self.id = "\(action.id)#\(field.id)"
        self.actionID = action.id
        self.fieldKey = field.id
        self.name = field.label
        let reqTag = field.isRequired ? "必填" : "可留空"
        self.detail = "\(field.kind.description) · \(reqTag) · 词典键名：\(field.id)"
    }

    var displayRepresentation: DisplayRepresentation {
        .init(title: "\(name)", subtitle: "\(detail)")
    }
}

@available(iOS 17.0, *)
struct DefaultGuestFieldQuery: EntityStringQuery {
    func suggestedEntities() async throws -> [GuestFieldOption] {
        GuestShortcutOptions.fields(forActionID: nil)
    }

    func entities(for identifiers: [String]) async throws -> [GuestFieldOption] {
        let all = GuestShortcutOptions.fields(forActionID: nil)
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [GuestFieldOption] {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return GuestShortcutOptions.fields(forActionID: nil) }
        return GuestShortcutOptions.fields(forActionID: nil).filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) || $0.fieldKey.localizedCaseInsensitiveContains(trimmed)
        }
    }
}

@available(iOS 17.0, *)
struct GuestChoiceOption: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "参数选项值"
    static let defaultQuery = DefaultGuestChoiceQuery()

    let id: String
    let fieldID: String
    let value: String
    let name: String

    init(fieldID: String, choice: GuestShortcutField.Choice) {
        let encoded = Data(choice.id.utf8).base64EncodedString()
        self.id = "\(fieldID)=\(encoded)"
        self.fieldID = fieldID
        self.value = choice.id
        self.name = choice.label
    }

    var displayRepresentation: DisplayRepresentation {
        if name == value {
            return .init(title: "\(name)")
        }
        return .init(title: "\(name)", subtitle: "\(value)")
    }
}

@available(iOS 17.0, *)
struct DefaultGuestChoiceQuery: EntityStringQuery {
    func suggestedEntities() async throws -> [GuestChoiceOption] {
        GuestShortcutOptions.choices(forFieldID: nil)
    }

    func entities(for identifiers: [String]) async throws -> [GuestChoiceOption] {
        let all = GuestShortcutOptions.choices(forFieldID: nil)
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [GuestChoiceOption] {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return GuestShortcutOptions.choices(forFieldID: nil) }
        return GuestShortcutOptions.choices(forFieldID: nil).filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) || $0.value.localizedCaseInsensitiveContains(trimmed)
        }
    }
}

// MARK: - Per-Intent Isolated Queries & DynamicOptionsProviders

@available(iOS 17.0, *)
struct PrepareActionQuery: EntityStringQuery {
    @IntentParameterDependency<PrepareGuestArgumentsIntent>(\.$app) var intent

    func suggestedEntities() async throws -> [GuestActionOption] {
        guard let appID = intent?.app.id else { return [] }
        return GuestShortcutOptions.actions(forAppID: appID)
    }

    func entities(for identifiers: [String]) async throws -> [GuestActionOption] {
        let all = GuestShortcutOptions.actions(forAppID: nil)
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [GuestActionOption] {
        let base = try await suggestedEntities()
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) || $0.detail.localizedCaseInsensitiveContains(trimmed)
        }
    }
}

@available(iOS 17.0, *)
struct PrepareFieldOptionsProvider: DynamicOptionsProvider {
    @IntentParameterDependency<PrepareGuestArgumentsIntent>(\.$action) var intent

    func results() async throws -> [GuestFieldOption] {
        guard let actionID = intent?.action.id else { return [] }
        return GuestShortcutOptions.fields(forActionID: actionID)
    }
}

@available(iOS 17.0, *)
struct SetParamActionQuery: EntityStringQuery {
    @IntentParameterDependency<SetGuestArgumentIntent>(\.$app) var intent

    func suggestedEntities() async throws -> [GuestActionOption] {
        guard let appID = intent?.app.id else { return [] }
        return GuestShortcutOptions.actions(forAppID: appID)
    }

    func entities(for identifiers: [String]) async throws -> [GuestActionOption] {
        let all = GuestShortcutOptions.actions(forAppID: nil)
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [GuestActionOption] {
        let base = try await suggestedEntities()
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) || $0.detail.localizedCaseInsensitiveContains(trimmed)
        }
    }
}

@available(iOS 17.0, *)
struct SetParamFieldQuery: EntityStringQuery {
    @IntentParameterDependency<SetGuestArgumentIntent>(\.$action) var intent

    func suggestedEntities() async throws -> [GuestFieldOption] {
        guard let actionID = intent?.action.id else { return [] }
        return GuestShortcutOptions.fields(forActionID: actionID)
    }

    func entities(for identifiers: [String]) async throws -> [GuestFieldOption] {
        let all = GuestShortcutOptions.fields(forActionID: nil)
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [GuestFieldOption] {
        let base = try await suggestedEntities()
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) || $0.fieldKey.localizedCaseInsensitiveContains(trimmed)
        }
    }
}

@available(iOS 17.0, *)
struct SetParamChoiceQuery: EntityStringQuery {
    @IntentParameterDependency<SetGuestArgumentIntent>(\.$field) var intent

    func suggestedEntities() async throws -> [GuestChoiceOption] {
        guard let fieldID = intent?.field.id else { return [] }
        return GuestShortcutOptions.choices(forFieldID: fieldID)
    }

    func entities(for identifiers: [String]) async throws -> [GuestChoiceOption] {
        let all = GuestShortcutOptions.choices(forFieldID: nil)
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [GuestChoiceOption] {
        let base = try await suggestedEntities()
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) || $0.value.localizedCaseInsensitiveContains(trimmed)
        }
    }
}

@available(iOS 17.0, *)
struct RunActionQuery: EntityStringQuery {
    @IntentParameterDependency<RunGuestActionIntent>(\.$app) var intent

    func suggestedEntities() async throws -> [GuestActionOption] {
        guard let appID = intent?.app.id else { return [] }
        return GuestShortcutOptions.actions(forAppID: appID)
    }

    func entities(for identifiers: [String]) async throws -> [GuestActionOption] {
        let all = GuestShortcutOptions.actions(forAppID: nil)
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [GuestActionOption] {
        let base = try await suggestedEntities()
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed) || $0.detail.localizedCaseInsensitiveContains(trimmed)
        }
    }
}
