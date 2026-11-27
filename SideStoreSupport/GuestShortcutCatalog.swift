import Foundation

struct GuestShortcutCatalog {
    struct App {
        let id: String
        let name: String
        let actions: [Action]
    }

    struct Action {
        let id: String
        let name: String
        let fields: [GuestShortcutField]

        var parameterGuide: String {
            guard !fields.isEmpty else { return "No parameters" }
            return fields.map { field in
                field.required && field.defaultValue == nil ? "\(field.label) (required)" : field.label
            }.joined(separator: ", ")
        }
    }

    static let sideStoreID = "builtin:SideStore"
    static let refreshKey = "RefreshAllIntent"

    static func app(at url: URL, id: String) -> App? {
        let metadataDirectory = "Metadata.appintents"
        let fileName = "extract.actionsdata"
        let info = propertyList(at: url.appendingPathComponent("Info.plist"))
        let settings = propertyList(at: url.appendingPathComponent("LCAppInfo.plist"))
        guard settings["isHidden"] as? Bool != true, settings["isLocked"] as? Bool != true else {
            return nil
        }

        let name = info["CFBundleDisplayName"] as? String
            ?? info["CFBundleName"] as? String
            ?? url.deletingPathExtension().lastPathComponent
        let locations = [("", url)]
            + bundleDirectories(in: url.appendingPathComponent("PlugIns"), extension: "appex").map {
                ("PlugIns/\($0.lastPathComponent)", $0)
            }
            + bundleDirectories(in: url.appendingPathComponent("Frameworks"), extension: "framework").map {
                ("Frameworks/\($0.lastPathComponent)", $0)
            }

        var actions: [Action] = []
        for (path, bundleURL) in locations {
            let file = bundleURL.appendingPathComponent(metadataDirectory).appendingPathComponent(fileName)
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= 8_000_000,
                  let data = try? Data(contentsOf: file),
                  let metadata = try? JSONDecoder().decode(Metadata.self, from: data) else { continue }

            for (key, definition) in metadata.actions where definition.isDiscoverable != false {
                let fields = (definition.parameters ?? []).map { $0.field(using: metadata.enums ?? []) }
                actions.append(Action(
                    id: "\(id)/\(path)/\(key)",
                    name: definition.title?.key ?? key,
                    fields: fields
                ))
            }
        }

        guard !actions.isEmpty else { return nil }
        return App(id: id, name: name, actions: actions.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    static func bundleDirectories(in root: URL, extension suffix: String) -> [URL] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let children = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        )) ?? []
        return children.filter { child in
            guard child.pathExtension == suffix, let values = try? child.resourceValues(forKeys: keys) else {
                return false
            }
            return values.isDirectory == true && values.isSymbolicLink != true
        }
    }

    private static func propertyList(at url: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: url),
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dictionary = values as? [String: Any] else { return [:] }
        return dictionary
    }

    private struct Metadata: Decodable {
        let actions: [String: Definition]
        let enums: [Enumeration]?
    }

    private struct Definition: Decodable {
        let title: Title?
        let isDiscoverable: Bool?
        let parameters: [Parameter]?
    }

    private struct Title: Decodable {
        let key: String?
    }

    private struct Parameter: Decodable {
        let name: String
        let title: Title?
        let isOptional: Bool?
        let valueType: ValueType?

        let dynamicOptionsSupport: Int?
        private var typeSpecificMetadata: ParameterMetadata?

        private enum CodingKeys: String, CodingKey {
            case name, title, isOptional, valueType, dynamicOptionsSupport, typeSpecificMetadata
        }

        init(from decoder: Decoder) throws {
            let keys = try decoder.container(keyedBy: CodingKeys.self)
            name = try keys.decode(String.self, forKey: .name)
            title = try? keys.decode(Title.self, forKey: .title)
            isOptional = try? keys.decode(Bool.self, forKey: .isOptional)
            valueType = try? keys.decode(ValueType.self, forKey: .valueType)
            dynamicOptionsSupport = try? keys.decode(Int.self, forKey: .dynamicOptionsSupport)
            typeSpecificMetadata = try? keys.decode(ParameterMetadata.self, forKey: .typeSpecificMetadata)
        }

        func field(using enums: [Enumeration]) -> GuestShortcutField {
            let kind = inputKind(using: enums)
            let candidate = typeSpecificMetadata?.defaultValue?.value
            let defaultValue: String?
            if case .boolean = kind {
                defaultValue = ["0": "false", "1": "true", "false": "false", "true": "true"][candidate ?? ""]
            } else {
                defaultValue = candidate.flatMap { kind.accepts($0) ? $0 : nil }
            }
            return GuestShortcutField(
                id: name, label: title?.key ?? name, kind: kind,
                defaultValue: defaultValue, required: isOptional == false
            )
        }

        private func inputKind(using enums: [Enumeration]) -> GuestShortcutField.Kind {
            if (dynamicOptionsSupport ?? 0) > 0 || valueType?.entity != nil {
                return .unavailable("Options are provided by the app at runtime")
            }
            if let id = valueType?.linkEnumeration?.wrapper.identifier {
                let choices = enums.first { $0.identifier == id }?.cases.compactMap { item -> GuestShortcutField.Choice? in
                    guard !item.identifier.isEmpty else { return nil }
                    return .init(item.identifier, label: item.displayRepresentation?.title?.key)
                } ?? []
                return choices.isEmpty ? .unavailable("This app does not declare its options here") : .choice(choices)
            }
            switch valueType?.primitive?.wrapper.typeIdentifier {
            case 0: return .text
            case 1: return .boolean
            case 2: return .integer
            case 7: return .decimal
            case 11: return .url
            default: return .unavailable("This parameter type needs app support")
            }
        }
    }

    private struct ValueType: Decodable {
        let primitive: Primitive?
        let entity: Entity?
        let linkEnumeration: EnumReference?

        struct Primitive: Decodable {
            let wrapper: TypeInfo

            struct TypeInfo: Decodable {
                let typeIdentifier: Int?
            }
        }

        struct Entity: Decodable {}

        struct EnumReference: Decodable {
            let wrapper: Reference

            struct Reference: Decodable {
                let identifier: String?
            }
        }
    }

    private struct Enumeration: Decodable {
        let identifier: String
        let cases: [Item]

        struct Item: Decodable {
            let identifier: String
            let displayRepresentation: Display?

            struct Display: Decodable {
                let title: Title?
            }
        }
    }

    private struct ParameterMetadata: Decodable {
        var defaultValue: Scalar?

        init(from decoder: Decoder) throws {
            var entries = try decoder.unkeyedContainer()
            // App Intents emits an array of alternating keys and values.
            while !entries.isAtEnd {
                let key = try? String(from: entries.superDecoder())
                guard !entries.isAtEnd else { break }
                let value = try entries.superDecoder()
                if key == "LNValueTypeSpecificMetadataKeyDefaultValue" {
                    defaultValue = try? Scalar(from: value)
                }
            }
        }
    }

    private struct Scalar: Decodable {
        let int: Wrapped<Int>?
        let double: Wrapped<Double>?
        let string: Wrapped<String>?

        var value: String? {
            if let string { return string.wrapper }
            if let int { return String(int.wrapper) }
            if let double { return String(double.wrapper) }
            return nil
        }

        struct Wrapped<Value: Decodable>: Decodable {
            let wrapper: Value
        }
    }
}
