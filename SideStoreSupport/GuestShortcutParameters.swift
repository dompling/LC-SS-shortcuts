import Foundation

struct GuestShortcutField {
    struct Choice: Identifiable, Equatable {
        let id: String
        let label: String

        init(_ id: String, label: String? = nil) {
            self.id = id
            self.label = label ?? id
        }
    }

    enum Kind {
        case text, integer, decimal, boolean, url, choice([Choice]), unavailable(String)

        var choices: [Choice] {
            switch self {
            case .boolean: return [Choice("true", label: "Yes"), Choice("false", label: "No")]
            case .choice(let choices): return choices
            default: return []
            }
        }

        var isEditable: Bool {
            if case .unavailable = self { return false }
            return true
        }

        func accepts(_ value: String) -> Bool {
            switch self {
            case .text: return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .integer: return Int(value) != nil
            case .boolean: return ["true", "false"].contains(value)
            case .choice(let choices): return choices.contains { $0.id == value }
            case .decimal: return Double(value)?.isFinite == true
            case .url:
                guard let components = URLComponents(string: value) else { return false }
                return components.scheme?.isEmpty == false
            case .unavailable: return false
            }
        }
    }

    let id: String
    let label: String
    let kind: Kind
    var defaultValue: String? = nil
    var required = false
}

struct GuestShortcutPreset: Codable, Identifiable {
    var id = UUID()
    let actionID: String
    let name: String
    let values: [String: String]
}

struct GuestShortcutPresetStore {
    let directory: URL

    func list() -> [GuestShortcutPreset] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file in
            guard file.pathExtension == "json", let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else {
                return nil
            }
            return load(id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func load(_ id: UUID) -> GuestShortcutPreset? {
        guard let data = try? Data(contentsOf: file(id)),
              let preset = try? JSONDecoder().decode(GuestShortcutPreset.self, from: data),
              preset.id == id else { return nil }
        return preset
    }

    func save(_ preset: GuestShortcutPreset) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(preset).write(to: file(preset.id), options: .atomic)
    }

    func remove(_ id: UUID) throws {
        try FileManager.default.removeItem(at: file(id))
    }

    private func file(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("json")
    }
}

enum GuestShortcutParameters {
    static func resolve(
        fields: [GuestShortcutField],
        preset: [String: String] = [:],
        overrides: [String: String] = [:],
        requireComplete: Bool = true
    ) throws -> [String: String] {
        let supplied = preset.merging(overrides) { _, latest in latest }
        let fieldIDs = Set(fields.map(\.id))
        if let unknown = supplied.keys.sorted().first(where: { !fieldIDs.contains($0) }) {
            throw Failure.unknown(unknown)
        }
        var resolved: [String: String] = [:]
        for field in fields {
            if let value = supplied[field.id] ?? field.defaultValue {
                guard field.kind.accepts(value) else { throw Failure.invalid(field.label) }
                resolved[field.id] = value
            } else if field.required && requireComplete {
                throw Failure.missing(field.label)
            }
        }
        return resolved
    }

    enum Failure: LocalizedError {
        case unknown(String), invalid(String), missing(String)

        var errorDescription: String? {
            switch self {
            case .unknown(let field): return "Unknown parameter: \(field)."
            case .invalid(let field): return "Invalid value for \(field)."
            case .missing(let field): return "Enter a value for \(field)."
            }
        }
    }
}
