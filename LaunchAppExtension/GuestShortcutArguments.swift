import AppIntents
import CoreFoundation
import Foundation
import UniformTypeIdentifiers

struct ArgumentError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

enum GuestShortcutArguments {
    private static let truthyTokens: Set<String> = ["true", "1", "yes", "y", "on", "是", "开", "开启", "真"]
    private static let falsyTokens: Set<String> = ["false", "0", "no", "n", "off", "否", "关", "关闭", "假"]

    /// Parse and validate raw JSON data (from Shortcuts Dictionary or JSON file) against declared action fields.
    static func readData(_ rawData: Data?, fields: [GuestShortcutField]) throws -> [String: Any] {
        guard let rawData else { return [:] }
        let trimmedText = String(data: rawData, encoding: .utf8)?
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedText.isEmpty {
            return [:]
        }
        guard let normalizedData = trimmedText.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: normalizedData),
              let rawDict = parsed as? [String: Any] else {
            throw ArgumentError(message: "已有参数需要一个 JSON 词典对象。")
        }

        var validated: [String: Any] = [:]
        for (key, rawValue) in rawDict {
            if rawValue is NSNull { continue }
            guard let field = fields.first(where: { $0.id == key }) else {
                throw ArgumentError(message: "所选动作没有这个参数：\(key)")
            }
            validated[key] = try coerce(rawValue, for: field)
        }
        return validated
    }

    @available(iOS 17.0, *)
    static func read(_ input: IntentFile?, fields: [GuestShortcutField]) throws -> [String: Any] {
        try readData(input?.data, fields: fields)
    }

    /// Combine parameter files in list order. The last value wins for duplicate keys.
    static func mergeData(_ inputs: [Data]) throws -> [String: Any] {
        guard !inputs.isEmpty else {
            throw ArgumentError(message: "请至少添加一个「Guest App 参数」的结果。")
        }
        var merged: [String: Any] = [:]
        for (index, data) in inputs.enumerated() {
            guard let object = try? JSONSerialization.jsonObject(with: data),
                  let dictionary = object as? [String: Any] else {
                throw ArgumentError(message: "参数列表的第 \(index + 1) 项不是有效的 JSON 词典，请选择前面「Guest App 参数」的结果。")
            }
            merged.merge(dictionary) { _, latest in latest }
        }
        return merged
    }

    /// Coerce values coming from Shortcuts Dictionary, Magic Variables, or choice dropdowns into canonical JSON types.
    static func coerce(_ raw: Any, for field: GuestShortcutField) throws -> Any {
        let number = raw as? NSNumber
        let isBoolean = number.map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false

        switch field.kind {
        case .text:
            if let text = raw as? String { return text }
            if let url = raw as? URL { return url.absoluteString }
            if let number {
                return isBoolean ? (number.boolValue ? "true" : "false") : number.stringValue
            }
            throw ArgumentError(message: "「\(field.label)」需要文本。")

        case .url:
            let candidate: String?
            if let url = raw as? URL {
                candidate = url.absoluteString
            } else if let text = raw as? String {
                candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                candidate = nil
            }
            // Reason: URL(string: "hello") succeeds as a relative path; require an explicit scheme for Shortcuts URLs.
            guard let candidate,
                  !candidate.isEmpty,
                  let components = URLComponents(string: candidate),
                  let scheme = components.scheme,
                  !scheme.isEmpty,
                  URL(string: candidate) != nil else {
                throw ArgumentError(message: "「\(field.label)」需要包含协议头的有效网址（例如 https://...）。")
            }
            return candidate

        case .integer:
            if !isBoolean, let number, let exact = Int(exactly: number) {
                return exact
            }
            if let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = Int(text) {
                return parsed
            }
            throw ArgumentError(message: "「\(field.label)」需要整数。")

        case .decimal:
            if !isBoolean, let number, number.doubleValue.isFinite {
                return number.doubleValue
            }
            if let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = Double(text),
               parsed.isFinite {
                return parsed
            }
            throw ArgumentError(message: "「\(field.label)」需要数字。")

        case .boolean:
            if isBoolean, let number {
                return number.boolValue
            }
            if !isBoolean, let number {
                if number == 1 { return true }
                if number == 0 { return false }
            }
            if let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                if truthyTokens.contains(text) { return true }
                if falsyTokens.contains(text) { return false }
            }
            throw ArgumentError(message: "「\(field.label)」需要布尔值（是/否、true/false、1/0）。")

        case .choice(let choices):
            let candidate: String?
            if let text = raw as? String {
                candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if !isBoolean, let number {
                candidate = number.stringValue
            } else {
                candidate = nil
            }
            guard let candidate, !candidate.isEmpty else {
                throw ArgumentError(message: "「\(field.label)」需要从可用选项中选择。")
            }
            if let exactID = choices.first(where: { $0.id == candidate }) {
                return exactID.id
            }
            let caseInsensitiveIDs = choices.filter { $0.id.caseInsensitiveCompare(candidate) == .orderedSame }
            if caseInsensitiveIDs.count == 1 {
                return caseInsensitiveIDs[0].id
            }
            let exactLabels = choices.filter { $0.label == candidate }
            if exactLabels.count == 1 {
                return exactLabels[0].id
            }
            let caseInsensitiveLabels = choices.filter { $0.label.caseInsensitiveCompare(candidate) == .orderedSame }
            if caseInsensitiveLabels.count == 1 {
                return caseInsensitiveLabels[0].id
            }
            let allowed = choices.map { $0.label == $0.id ? $0.id : "\($0.label)（\($0.id)）" }.joined(separator: "、")
            throw ArgumentError(message: "「\(field.label)」不支持取值「\(candidate)」，可选值：\(allowed)。")

        case .unavailable(let reason):
            throw ArgumentError(message: "「\(field.label)」暂不支持传参：\(reason)。")
        }
    }

    /// Fill declared default values and optionally enforce that all required parameters are present.
    static func finalize(
        _ values: [String: Any],
        fields: [GuestShortcutField],
        checkRequired: Bool
    ) throws -> [String: Any] {
        var resolved = values
        for field in fields {
            if resolved[field.id] == nil,
               field.kind.isEditable,
               let defaultText = field.defaultValue,
               let defaultCoerced = try? coerce(defaultText, for: field) {
                resolved[field.id] = defaultCoerced
            }
            if checkRequired && field.isRequired && resolved[field.id] == nil {
                if case .unavailable(let reason) = field.kind {
                    throw ArgumentError(message: "必填参数「\(field.label)」暂不支持直接传参：\(reason)。")
                }
                throw ArgumentError(message: "缺少必填参数：「\(field.label)」（键名：\(field.id)）。")
            }
        }
        return resolved
    }

    static func encodeJSON(_ values: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
    }

    @available(iOS 17.0, *)
    static func file(_ values: [String: Any], filename: String = "动作参数.json") throws -> IntentFile {
        let data = try encodeJSON(values)
        return IntentFile(data: data, filename: filename, type: .json)
    }
}

@available(iOS 17.0, macOS 14.0, *)
enum GuestShortcutResponseDecoder {
    /// Decode the guest app's bridge response into its exact native output:
    /// - nil when the guest action returned Void
    /// - IntentFile with original UTType/bytes for file/text/JSON outputs
    /// - failure(ArgumentError) when the guest action threw an error
    static func decode(responseURL: URL, binaryURL: URL) throws -> Result<IntentFile?, ArgumentError>? {
        guard FileManager.default.fileExists(atPath: responseURL.path),
              let rawData = try? Data(contentsOf: responseURL),
              !rawData.isEmpty,
              let parsed = try? JSONSerialization.jsonObject(with: rawData),
              let dict = parsed as? [String: Any] else {
            return nil
        }

        let success = (dict["success"] as? Bool) ?? false
        if !success {
            let errorText = (dict["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (dict["text"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? "应用动作执行失败。"
            return .failure(ArgumentError(message: errorText))
        }

        let kind = (dict["kind"] as? String) ?? "auto"
        switch kind {
        case "empty":
            return .success(nil)

        case "file":
            guard let fileBytes = try? Data(contentsOf: binaryURL) else {
                return .success(nil)
            }
            let typeID = (dict["typeIdentifier"] as? String) ?? ""
            let utType = UTType(typeID) ?? .data
            let defaultName = utType.preferredFilenameExtension.map { "output.\($0)" } ?? "output"
            let filename = (dict["filename"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? defaultName
            return .success(IntentFile(data: fileBytes, filename: filename, type: utType))

        case "text":
            guard let textValue = dict["value"] as? String else {
                return .success(nil)
            }
            return .success(IntentFile(data: Data(textValue.utf8), filename: "output.txt", type: .plainText))

        case "json":
            guard let payload = dict["value"], !(payload is NSNull), JSONSerialization.isValidJSONObject(payload) else {
                return .success(nil)
            }
            let encoded = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            return .success(IntentFile(data: encoded, filename: "output.json", type: .json))

        default:
            if let text = (dict["text"] as? String), !text.isEmpty {
                return .success(IntentFile(data: Data(text.utf8), filename: "output.txt", type: .plainText))
            }
            return .success(nil)
        }
    }
}
