import Foundation

struct GuestShortcutCatalog {
    struct App {
        let id: String
        let name: String
        let actions: [Action]
    }

    struct Action {
        let id: String
        let key: String
        let name: String
        let parameters: [Parameter]

        var parameterGuide: String {
            guard !parameters.isEmpty else { return "No parameters · leave empty or enter {}" }

            var example: [String: Any] = [:]
            let fields = parameters.map { parameter in
                if let value = parameter.example { example[parameter.name] = value }
                let requirement = parameter.isOptional == true ? "optional" : "required"
                return "\(parameter.name) (\(parameter.kind), \(requirement))"
            }.joined(separator: ", ")
            guard !example.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: example, options: [.sortedKeys, .withoutEscapingSlashes]),
                  let json = String(data: data, encoding: .utf8) else { return fields }
            return "\(json) · \(fields)"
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
                actions.append(Action(
                    id: "\(id)/\(path)/\(key)",
                    key: key,
                    name: definition.title?.key ?? key,
                    parameters: definition.parameters ?? []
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
    }

    private struct Definition: Decodable {
        let title: Title?
        let isDiscoverable: Bool?
        let parameters: [Parameter]?
    }

    struct Title: Decodable {
        let key: String?
    }

    struct Parameter: Decodable {
        let name: String
        let title: Title?
        let isOptional: Bool?
        let valueType: ValueType?

        var kind: String {
            switch valueType?.primitive?.wrapper.typeIdentifier {
            case 0: return "text"
            case 11: return "URL"
            default:
                if valueType?.intents?.wrapper.typeIdentifier == 12 { return "file input" }
                if valueType?.entity != nil { return "app item" }
                return "app-defined input"
            }
        }

        var example: Any? {
            switch valueType?.primitive?.wrapper.typeIdentifier {
            case 0: return "<\(title?.key ?? name)>"
            case 11: return "https://example.com"
            default: return nil
            }
        }
    }

    struct ValueType: Decodable {
        let primitive: WrappedType?
        let intents: WrappedType?
        let entity: WrappedType?
    }

    struct WrappedType: Decodable {
        let wrapper: TypeInfo
    }

    struct TypeInfo: Decodable {
        let typeIdentifier: Int?
    }
}
