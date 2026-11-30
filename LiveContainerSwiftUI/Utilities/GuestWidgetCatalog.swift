import Foundation

struct GuestShortcutCatalog {
    static let builtinTestAppID = "builtin:LiveContainer"
    static let builtinTestActionID = "builtin:LiveContainer//TestActionParameters"
    static let sideStoreAppID = "builtin:SideStore"

    struct App {
        let id: String
        let name: String
        let bundleIdentifier: String
        let bundleFolderName: String
        let actions: [Action]
    }

    struct Action {
        let id: String
        let name: String
        let bundlePath: String
        let intentIdentifier: String
        let mangledTypeName: String?
        let fullyQualifiedTypeName: String?
        let openAppWhenRun: Bool
        let hasDeclaredOutput: Bool
        let fields: [GuestShortcutField]

        var parameterGuide: String {
            let paramsPart = fields.isEmpty
                ? "无需填写参数"
                : fields.map { $0.isRequired ? "\($0.label)（必填）" : $0.label }.joined(separator: "、")
            let outputPart = hasDeclaredOutput ? "有返回结果" : "无返回值（可能有提示）"
            return "\(paramsPart) · \(outputPart)"
        }
    }

    /// Built-in end-to-end verification app and action so users can test Track A/B/C without extra guest setup.
    static func builtinTestApp() -> App {
        let fields: [GuestShortcutField] = [
            GuestShortcutField(
                id: "message",
                label: "内容",
                kind: .text,
                isOptional: false,
                defaultValue: nil,
                runtimeType: .primitive(0)
            ),
            GuestShortcutField(
                id: "count",
                label: "次数",
                kind: .integer,
                isOptional: true,
                defaultValue: "1",
                runtimeType: .primitive(2)
            ),
            GuestShortcutField(
                id: "mode",
                label: "模式",
                kind: .choice([
                    .init(id: "fast", label: "快速"),
                    .init(id: "strict", label: "精确")
                ]),
                isOptional: true,
                defaultValue: "fast",
                runtimeType: .enumeration("TestExecutionMode")
            ),
            GuestShortcutField(
                id: "enabled",
                label: "启用开关",
                kind: .boolean,
                isOptional: true,
                defaultValue: "true",
                runtimeType: .primitive(1)
            ),
            GuestShortcutField(
                id: "endpoint",
                label: "回调网址",
                kind: .url,
                isOptional: true,
                defaultValue: nil,
                runtimeType: .primitive(11)
            )
        ]
        let action = Action(
            id: builtinTestActionID,
            name: "测试动态参数",
            bundlePath: "",
            intentIdentifier: "TestActionParameters",
            mangledTypeName: nil,
            fullyQualifiedTypeName: nil,
            openAppWhenRun: false,
            hasDeclaredOutput: true,
            fields: fields
        )
        return App(
            id: builtinTestAppID,
            name: "LiveContainer（内置测试）",
            bundleIdentifier: "com.kdt.livecontainer.builtin-test",
            bundleFolderName: "LiveContainer",
            actions: [action]
        )
    }

    static func app(at url: URL, id: String) -> App? {
        let metadataDirectory = "Metadata.appintents"
        let fileName = "extract.actionsdata"
        let info = propertyList(at: url.appendingPathComponent("Info.plist"))
        let settings = propertyList(at: url.appendingPathComponent("LCAppInfo.plist"))
        guard settings["isHidden"] as? Bool != true, settings["isLocked"] as? Bool != true else {
            return nil
        }

        let fallbackName = url.deletingPathExtension().lastPathComponent
        let name = (info["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (info["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? fallbackName
        let mainBundleID = (info["CFBundleIdentifier"] as? String) ?? fallbackName
        let bundleFolderName = id == sideStoreAppID ? "builtinSideStore" : url.lastPathComponent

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

            let subInfo = path.isEmpty ? info : propertyList(at: bundleURL.appendingPathComponent("Info.plist"))
            let targetBundleID = (subInfo["CFBundleIdentifier"] as? String) ?? mainBundleID
            let resources = Bundle(url: bundleURL)

            func localize(_ title: Title?, fallback: String) -> String {
                guard let key = title?.key, !key.isEmpty else { return fallback }
                return resources?.localizedString(forKey: key, value: key, table: title?.table) ?? key
            }

            for (key, definition) in metadata.actions where definition.isDiscoverable != false {
                let fields = (definition.parameters ?? []).map {
                    $0.field(using: metadata.enums ?? [], label: localize)
                }
                func nonEmpty(_ text: String?) -> String? {
                    guard let text, !text.isEmpty else { return nil }
                    return text
                }
                let resolvedMangled = nonEmpty(definition.mangledTypeNameV2)
                    ?? nonEmpty(definition.mangledTypeName)
                    ?? nonEmpty(definition.mangledTypeNameByBundleIdentifierV2?[targetBundleID])
                    ?? nonEmpty(definition.mangledTypeNameByBundleIdentifierV2?[mainBundleID])
                    ?? nonEmpty(definition.mangledTypeNameByBundleIdentifier?[targetBundleID])
                    ?? nonEmpty(definition.mangledTypeNameByBundleIdentifier?[mainBundleID])
                    ?? definition.mangledTypeNameByBundleIdentifierV2?.keys.sorted().compactMap {
                        nonEmpty(definition.mangledTypeNameByBundleIdentifierV2?[$0])
                    }.first
                    ?? definition.mangledTypeNameByBundleIdentifier?.keys.sorted().compactMap {
                        nonEmpty(definition.mangledTypeNameByBundleIdentifier?[$0])
                    }.first

                let hasOutput = definition.outputType != nil || ((definition.outputFlags ?? 0) != 0)
                actions.append(Action(
                    id: "\(id)/\(path)/\(key)",
                    name: localize(definition.title, fallback: key),
                    bundlePath: path,
                    intentIdentifier: key,
                    mangledTypeName: resolvedMangled,
                    fullyQualifiedTypeName: nonEmpty(definition.fullyQualifiedTypeName),
                    openAppWhenRun: definition.openAppWhenRun ?? false,
                    hasDeclaredOutput: hasOutput,
                    fields: fields
                ))
            }
        }

        guard !actions.isEmpty else { return nil }
        return App(
            id: id,
            name: name,
            bundleIdentifier: mainBundleID,
            bundleFolderName: bundleFolderName,
            actions: actions.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        )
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

    private struct AnyJSONObject: Decodable {
        private struct DynamicKey: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: Decoder) throws {
            if (try? decoder.container(keyedBy: DynamicKey.self)) != nil { return }
            if (try? decoder.unkeyedContainer()) != nil { return }
            _ = try decoder.singleValueContainer()
        }
    }

    private struct Definition: Decodable {
        let title: Title?
        let isDiscoverable: Bool?
        let openAppWhenRun: Bool?
        let outputFlags: Int?
        let outputType: AnyJSONObject?
        let fullyQualifiedTypeName: String?
        let mangledTypeName: String?
        let mangledTypeNameV2: String?
        let mangledTypeNameByBundleIdentifier: [String: String]?
        let mangledTypeNameByBundleIdentifierV2: [String: String]?
        let parameters: [Parameter]?
    }

    private struct Title: Decodable {
        let key: String?
        let table: String?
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

        func field(using enums: [Enumeration], label: (Title?, String) -> String) -> GuestShortcutField {
            let (kind, runtimeType) = resolveKind(using: enums, label: label)
            let rawDefault = typeSpecificMetadata?.defaultValue?.stringValue
            let normalizedDefault: String?
            if case .boolean = kind, let rawDefault {
                normalizedDefault = ["0": "false", "1": "true", "false": "false", "true": "true"][rawDefault.lowercased()]
            } else {
                normalizedDefault = rawDefault
            }
            return GuestShortcutField(
                id: name,
                label: label(title, name),
                kind: kind,
                isOptional: isOptional ?? false,
                defaultValue: normalizedDefault,
                runtimeType: runtimeType
            )
        }

        private func resolveKind(
            using enums: [Enumeration],
            label: (Title?, String) -> String
        ) -> (GuestShortcutField.Kind, GuestShortcutField.RuntimeValueSpec) {
            Self.resolveKind(
                valueType: valueType,
                dynamicOptionsSupport: dynamicOptionsSupport ?? 0,
                using: enums,
                label: label
            )
        }

        private static func resolveKind(
            valueType: ValueType?,
            dynamicOptionsSupport: Int,
            using enums: [Enumeration],
            label: (Title?, String) -> String
        ) -> (GuestShortcutField.Kind, GuestShortcutField.RuntimeValueSpec) {
            if let entityType = valueType?.entity?.wrapper.typeName, !entityType.isEmpty {
                return (.entity(typeName: entityType), .entity(typeName: entityType))
            }
            if let member = valueType?.array?.wrapper.memberValueType {
                let (memberKind, memberSpec) = resolveKind(
                    valueType: member,
                    dynamicOptionsSupport: 0,
                    using: enums,
                    label: label
                )
                guard memberKind.isEditable else {
                    return (.unavailable("列表中的项目需要在应用内填写，暂不能在这里传入"), .unsupported)
                }
                return (.array(member: memberKind), .array(element: memberSpec))
            }
            if let enumID = valueType?.linkEnumeration?.wrapper.identifier {
                let choices = enums.first { $0.identifier == enumID }?.cases.compactMap { item -> GuestShortcutField.Choice? in
                    guard !item.identifier.isEmpty else { return nil }
                    return .init(
                        id: item.identifier,
                        label: label(item.displayRepresentation?.title, item.identifier)
                    )
                } ?? []
                if !choices.isEmpty {
                    return (.choice(choices), .enumeration(enumID))
                }
                if dynamicOptionsSupport > 0 {
                    return (.unavailable("选项需由应用提供，暂不能在这里填写"), .unsupported)
                }
                return (.unavailable("应用未提供可选项目，暂不能在这里填写"), .unsupported)
            }
            if valueType?.searchCriteria?.wrapper.typeIdentifier == 0 {
                return (.text, .searchCriteria)
            }
            if let intentsID = valueType?.intents?.wrapper.typeIdentifier {
                if intentsID == 12 {
                    return (.file, .file)
                }
                return (.unavailable("需要在应用内选择文件或项目，暂不能在这里传入"), .unsupported)
            }
            guard let typeID = valueType?.primitive?.wrapper.typeIdentifier else {
                return (.unavailable("需要在应用内填写，暂不能在这里传入"), .unsupported)
            }
            switch typeID {
            case 0, 12: return (.text, .primitive(typeID))
            case 1: return (.boolean, .primitive(1))
            case 2, 3, 4, 5, 6: return (.integer, .primitive(typeID))
            case 7: return (.decimal, .primitive(7))
            case 8: return (.date, .primitive(8))
            case 11: return (.url, .primitive(11))
            default: return (.unavailable("需要在应用内填写，暂不能在这里传入"), .unsupported)
            }
        }
    }

    private final class ValueType: Decodable {
        let primitive: Primitive?
        let searchCriteria: Primitive?
        let entity: Entity?
        let linkEnumeration: EnumReference?
        let intents: Primitive?
        let array: List?

        private enum CodingKeys: String, CodingKey {
            case primitive, searchCriteria, entity, linkEnumeration, intents, array
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            primitive = try? container.decode(Primitive.self, forKey: .primitive)
            searchCriteria = try? container.decode(Primitive.self, forKey: .searchCriteria)
            entity = try? container.decode(Entity.self, forKey: .entity)
            linkEnumeration = try? container.decode(EnumReference.self, forKey: .linkEnumeration)
            intents = try? container.decode(Primitive.self, forKey: .intents)
            array = try? container.decode(List.self, forKey: .array)
        }

        struct Primitive: Decodable {
            let wrapper: TypeInfo
            struct TypeInfo: Decodable {
                let typeIdentifier: Int?
            }
        }

        struct Entity: Decodable {
            let wrapper: Wrapper
            struct Wrapper: Decodable {
                let typeName: String?
            }
        }

        struct EnumReference: Decodable {
            let wrapper: Reference
            struct Reference: Decodable {
                let identifier: String?
            }
        }

        struct List: Decodable {
            let wrapper: Wrapper
            struct Wrapper: Decodable {
                let memberValueType: ValueType?
                let capabilities: Int?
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
            // Reason: AppIntents serializes typeSpecificMetadata as an alternating [key, value, ...] array.
            while !entries.isAtEnd {
                let key = try? String(from: entries.superDecoder())
                guard !entries.isAtEnd else { break }
                let valueDecoder = try entries.superDecoder()
                if key == "LNValueTypeSpecificMetadataKeyDefaultValue" {
                    defaultValue = try? Scalar(from: valueDecoder)
                }
            }
        }
    }

    private struct Scalar: Decodable {
        let int: Wrapped<Int>?
        let double: Wrapped<Double>?
        let bool: Wrapped<Bool>?
        let string: Wrapped<String>?

        var stringValue: String? {
            if let string { return string.wrapper }
            if let bool { return bool.wrapper ? "true" : "false" }
            if let int { return String(int.wrapper) }
            if let double { return String(double.wrapper) }
            return nil
        }

        struct Wrapped<Value: Decodable>: Decodable {
            let wrapper: Value
        }
    }
}

struct GuestShortcutField {
    struct Choice: Equatable {
        let id: String
        let label: String
    }

    indirect enum RuntimeValueSpec: Equatable {
        case primitive(Int)
        case enumeration(String)
        case searchCriteria
        case file
        case array(element: RuntimeValueSpec)
        case entity(typeName: String)
        case unsupported

        var bridgeDescriptor: [String: Any] {
            switch self {
            case .primitive(let typeID):
                return ["kind": "primitive", "typeIdentifier": typeID]
            case .enumeration(let identifier):
                return ["kind": "enumeration", "enumerationIdentifier": identifier]
            case .searchCriteria:
                return ["kind": "searchCriteria"]
            case .file:
                return ["kind": "file"]
            case .array(let element):
                return ["kind": "array", "element": element.bridgeDescriptor]
            case .entity(let typeName):
                return ["kind": "entity", "typeName": typeName]
            case .unsupported:
                return ["kind": "unsupported"]
            }
        }
    }

    indirect enum Kind {
        case text, integer, decimal, boolean, url, date, file
        case choice([Choice])
        case array(member: Kind)
        case entity(typeName: String)
        case unavailable(String)

        var description: String {
            switch self {
            case .text: return "文本"
            case .integer: return "整数"
            case .decimal: return "数字"
            case .boolean: return "是 / 否"
            case .url: return "网址"
            case .date: return "日期时间"
            case .file: return "文件（Base64）"
            case .choice: return "选项"
            case .array(let member): return "列表（\(member.description)）"
            case .entity: return "实体（编号或名称）"
            case .unavailable(let detail): return detail
            }
        }

        var choices: [Choice] {
            switch self {
            case .boolean:
                return [Choice(id: "true", label: "是"), Choice(id: "false", label: "否")]
            case .choice(let list):
                return list
            default:
                return []
            }
        }

        var isEditable: Bool {
            if case .unavailable = self { return false }
            return true
        }
    }

    let id: String
    let label: String
    let kind: Kind
    let isOptional: Bool
    let defaultValue: String?
    let runtimeType: RuntimeValueSpec

    var isRequired: Bool {
        !isOptional && defaultValue == nil
    }
}
