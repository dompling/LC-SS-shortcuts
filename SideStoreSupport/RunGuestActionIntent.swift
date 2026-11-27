import AppIntents
import CoreFoundation
import Foundation

@available(iOS 17.0, *)
enum GuestShortcuts {
    static let testAppID = "builtin:LiveContainer"
    static let testActionID = "builtin:LiveContainer//TestActionParameters"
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
        let testFields = [
            GuestShortcutField(id: "text", label: "Text", kind: .text, required: true),
            GuestShortcutField(id: "count", label: "Count", kind: .integer, defaultValue: "5"),
            GuestShortcutField(id: "order", label: "Order", kind: .choice([.init("default"), .init("latest")]), defaultValue: "default"),
            GuestShortcutField(id: "includeDetails", label: "Include Details", kind: .boolean, defaultValue: "false")
        ]
        let testAction = GuestShortcutCatalog.Action(id: testActionID, name: "Test Background Parameters", fields: testFields)
        apps.insert(GuestShortcutCatalog.App(id: testAppID, name: "LiveContainer", actions: [testAction]), at: 0)
        return apps
    }

    static func supportsBackground(_ actionID: String) -> Bool {
        actionID == testActionID || actionID == "\(GuestShortcutCatalog.sideStoreID)//\(GuestShortcutCatalog.refreshKey)"
    }

    static func action(withID actionID: String) -> GuestShortcutCatalog.Action? {
        apps().lazy.flatMap(\.actions).first { $0.id == actionID }
    }

    static var presetStore: GuestShortcutPresetStore? {
        guard let path = UserDefaults.lcAppGroupPath(), !path.isEmpty else { return nil }
        let directory = URL(fileURLWithPath: path).appendingPathComponent("LiveContainer/ShortcutPresets", isDirectory: true)
        return GuestShortcutPresetStore(directory: directory)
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
                let availability = GuestShortcuts.supportsBackground(action.id) ? "" : " · Needs a background adapter"
                return ShortcutGuestAction(id: action.id, name: action.name, detail: action.parameterGuide + availability)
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

    @Parameter(title: "Parameter Preset")
    var preset: ShortcutGuestPreset?

    @Parameter(title: "Input Field")
    var field: ShortcutGuestField?

    @Parameter(title: "Input Option", description: "Pick a choice declared by the selected field.")
    var option: ShortcutGuestOption?

    @Parameter(title: "Input Value", description: "Enter text or connect a Shortcuts variable.")
    var input: String?

    @Parameter(title: "Advanced Parameters", description: "Optional parameters from Set LC Action Parameter or an existing JSON variable.")
    var parameters: String?

    static var parameterSummary: some ParameterSummary {
        Summary("In \(\.$app), run \(\.$action)") {
            \.$preset
            \.$field
            \.$option
            \.$input
            \.$parameters
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let selectedApp = GuestShortcuts.apps().first(where: { $0.id == app.id }),
              let selectedAction = selectedApp.actions.first(where: { $0.id == action.id }) else {
            throw RunError.actionUnavailable
        }
        guard GuestShortcuts.supportsBackground(selectedAction.id) else {
            throw RunError.adapterRequired
        }
        let fields = selectedAction.fields
        var presetValues: [String: String] = [:]
        if let preset {
            guard let id = UUID(uuidString: preset.id),
                  let saved = GuestShortcuts.presetStore?.load(id), saved.actionID == selectedAction.id else {
                throw RunError.presetUnavailable
            }
            presetValues = saved.values
        }
        var overrides = try Self.decodeParameters(parameters)
        if input != nil && option != nil { throw RunError.conflictingInput }
        if let field, field.actionID == selectedAction.id {
            if let option, option.fieldID == field.id {
                overrides[field.key] = option.value
            } else if let input {
                overrides[field.key] = input
            } else {
                throw RunError.incompleteInput
            }
        } else if field != nil || input != nil || option != nil {
            throw RunError.incompleteInput
        }
        let values = try GuestShortcutParameters.resolve(fields: fields, preset: presetValues, overrides: overrides)
        if selectedAction.id == GuestShortcuts.testActionID {
            return .result(value: try Self.encodeParameters(values))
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

    static func decodeParameters(_ text: String?) throws -> [String: String] {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [:] }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            throw RunError.invalidParameters
        }
        return try object.mapValues { value in
            if let text = value as? String { return text }
            if let number = value as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
                return number.stringValue
            }
            throw RunError.invalidParameters
        }
    }

    static func encodeParameters(_ values: [String: String]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(values), as: UTF8.self)
    }

    private enum RunError: LocalizedError {
        case actionUnavailable
        case adapterRequired
        case invalidParameters, presetUnavailable, incompleteInput, conflictingInput
        case sideStoreAppGroupUnavailable

        var errorDescription: String? {
            switch self {
            case .actionUnavailable: return "The selected LC app or action is no longer available."
            case .adapterRequired: return "This action was discovered in the app and requires an execution adapter."
            case .invalidParameters: return "Enter an object containing text, numbers, or boolean values."
            case .presetUnavailable: return "Choose a saved preset for the selected action."
            case .incompleteInput: return "Choose a field for this action and pick an option or enter a value."
            case .conflictingInput: return "Use Input Option or Input Value for the selected field."
            case .sideStoreAppGroupUnavailable:
                return "SideStore could not access its App Group. Install the LC+SideStore IPA with LiveProcess and the same App Group in the main app and extension."
            }
        }
    }
}

@available(iOS 17.0, *)
struct ShortcutGuestPreset: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "LC Action Preset" }
    static var defaultQuery: ShortcutGuestPresetQuery { ShortcutGuestPresetQuery() }

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

@available(iOS 17.0, *)
struct ShortcutGuestPresetQuery: EntityQuery {
    @IntentParameterDependency<RunGuestActionIntent>(\.$action)
    var intent

    func entities(for identifiers: [String]) async throws -> [ShortcutGuestPreset] {
        identifiers.compactMap { identifier in
            guard let id = UUID(uuidString: identifier), let preset = GuestShortcuts.presetStore?.load(id) else { return nil }
            return ShortcutGuestPreset(id: identifier, name: preset.name)
        }
    }

    func suggestedEntities() async throws -> [ShortcutGuestPreset] {
        guard let actionID = intent?.action.id else { return [] }
        return (GuestShortcuts.presetStore?.list() ?? []).filter { $0.actionID == actionID }.map {
            ShortcutGuestPreset(id: $0.id.uuidString, name: $0.name)
        }
    }
}

@available(iOS 17.0, *)
struct ShortcutGuestField: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "LC Action Input Field" }
    static var defaultQuery: ShortcutGuestFieldQuery { ShortcutGuestFieldQuery() }

    let actionID: String
    let key: String
    let label: String

    var id: String { "\(actionID):\(key)" }

    static func identifiers(from id: String) -> (actionID: String, key: String)? {
        guard let separator = id.lastIndex(of: ":") else { return nil }
        return (String(id[..<separator]), String(id[id.index(after: separator)...]))
    }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(label)") }
}

@available(iOS 17.0, *)
struct ShortcutGuestFieldQuery: EntityQuery {
    @IntentParameterDependency<RunGuestActionIntent>(\.$action)
    var intent

    func entities(for identifiers: [String]) async throws -> [ShortcutGuestField] {
        identifiers.compactMap { id in
            guard let identifiers = ShortcutGuestField.identifiers(from: id) else { return nil }
            return fields(for: identifiers.actionID).first { $0.key == identifiers.key }
        }
    }

    func suggestedEntities() async throws -> [ShortcutGuestField] {
        if let actionID = intent?.action.id { return fields(for: actionID) }
        return GuestShortcuts.apps().flatMap { app in
            app.actions.flatMap { fields(in: $0) }
        }
    }

    private func fields(for actionID: String) -> [ShortcutGuestField] {
        guard let action = GuestShortcuts.action(withID: actionID) else { return [] }
        return fields(in: action)
    }

    private func fields(in action: GuestShortcutCatalog.Action) -> [ShortcutGuestField] {
        action.fields.filter { $0.kind.isEditable }.map {
            ShortcutGuestField(actionID: action.id, key: $0.id, label: $0.label)
        }
    }
}

@available(iOS 17.0, *)
struct ShortcutGuestOption: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "LC Action Input Option" }
    static var defaultQuery: ShortcutGuestOptionQuery { ShortcutGuestOptionQuery() }

    let fieldID: String
    let value: String
    let label: String

    var id: String { "\(fieldID):\(Data(value.utf8).base64EncodedString())" }
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(label)") }
}

@available(iOS 17.0, *)
struct ShortcutGuestOptionQuery: EntityQuery {
    @IntentParameterDependency<RunGuestActionIntent>(\.$field)
    var intent

    func entities(for identifiers: [String]) async throws -> [ShortcutGuestOption] {
        identifiers.compactMap { identifier in
            guard let separator = identifier.lastIndex(of: ":") else { return nil }
            return options(for: String(identifier[..<separator])).first { $0.id == identifier }
        }
    }

    func suggestedEntities() async throws -> [ShortcutGuestOption] {
        guard let field = intent?.field else { return [] }
        return options(for: field.id)
    }

    private func options(for fieldID: String) -> [ShortcutGuestOption] {
        guard let identifiers = ShortcutGuestField.identifiers(from: fieldID),
              let field = GuestShortcuts.action(withID: identifiers.actionID)?.fields.first(where: { $0.id == identifiers.key }) else {
            return []
        }
        return field.kind.choices.map { ShortcutGuestOption(fieldID: fieldID, value: $0.id, label: $0.label) }
    }
}

@available(iOS 17.0, *)
struct SetGuestActionParameterIntent: AppIntent {
    static var title: LocalizedStringResource { "Set LC Action Parameter" }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Field")
    var field: ShortcutGuestField

    @Parameter(title: "Value")
    var value: String

    @Parameter(title: "Existing Parameters")
    var parameters: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Set \(\.$field) to \(\.$value)") {
            \.$parameters
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let fields = GuestShortcuts.action(withID: field.actionID)?.fields else {
            throw GuestShortcutParameters.Failure.unknown(field.label)
        }
        var values = try RunGuestActionIntent.decodeParameters(parameters)
        values[field.key] = value
        _ = try GuestShortcutParameters.resolve(fields: fields, overrides: values, requireComplete: false)
        return .result(value: try RunGuestActionIntent.encodeParameters(values))
    }
}
