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
            guard !fields.isEmpty else { return "无参数" }
            return fields.map(\.label).joined(separator: "、")
        }
    }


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
                let resources = Bundle(url: bundleURL)
                func label(_ title: Title?, fallback: String) -> String {
                    guard let key = title?.key else { return fallback }
                    return resources?.localizedString(forKey: key, value: key, table: title?.table) ?? key
                }
                let fields = (definition.parameters ?? []).map { $0.field(using: metadata.enums ?? [], label: label) }
                actions.append(Action(
                    id: "\(id)/\(path)/\(key)",
                    name: label(definition.title, fallback: key),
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
        let table: String?
    }

    private struct Parameter: Decodable {
        let name: String
        let title: Title?
        let valueType: ValueType?

        let dynamicOptionsSupport: Int?
        func field(using enums: [Enumeration], label: (Title?, String) -> String) -> GuestShortcutField {
            GuestShortcutField(id: name, label: label(title, name), kind: inputKind(using: enums, label: label))
        }

        private func inputKind(using enums: [Enumeration], label: (Title?, String) -> String) -> GuestShortcutField.Kind {
            if (dynamicOptionsSupport ?? 0) > 0 || valueType?.entity != nil {
                return .unavailable("需要应用提供候选项")
            }
            if let id = valueType?.linkEnumeration?.wrapper.identifier {
                let choices = enums.first { $0.identifier == id }?.cases.compactMap { item -> GuestShortcutField.Choice? in
                    guard !item.identifier.isEmpty else { return nil }
                    return .init(id: item.identifier, label: label(item.displayRepresentation?.title, item.identifier))
                } ?? []
                return choices.isEmpty ? .unavailable("未声明枚举选项") : .choice(choices)
            }
            switch valueType?.primitive?.wrapper.typeIdentifier {
            case 0: return .text
            case 1: return .boolean
            case 2: return .integer
            case 7: return .decimal
            case 11: return .url
            default: return .unavailable("此类型需要应用支持")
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

}

struct GuestShortcutField {
    struct Choice {
        let id: String
        let label: String
    }

    enum Kind {
        case text, integer, decimal, boolean, url, choice([Choice]), unavailable(String)

        var description: String {
            switch self {
            case .text: return "文本"
            case .integer: return "整数"
            case .decimal: return "数字"
            case .boolean: return "是 / 否"
            case .url: return "网址"
            case .choice: return "选项"
            case .unavailable(let detail): return detail
            }
        }
    }

    let id: String
    let label: String
    let kind: Kind
}
