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

    private static func strippingLeadingBOM(_ text: String) -> String {
        var result = text
        while result.hasPrefix("\u{FEFF}") {
            result.removeFirst()
        }
        return result
    }

    /// Parse and validate JSON text against declared action fields.
    static func readData(_ rawData: Data?, fields: [GuestShortcutField]) throws -> [String: Any] {
        guard let rawData else { return [:] }
        let decodedText = String(data: rawData, encoding: .utf8) ?? ""
        let trimmedText = strippingLeadingBOM(decodedText.trimmingCharacters(in: .whitespacesAndNewlines))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedText.isEmpty {
            return [:]
        }
        guard let normalizedData = trimmedText.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: normalizedData),
              let rawDict = parsed as? [String: Any] else {
            throw ArgumentError(message: "参数需要一段 JSON 词典文本，例如 {\"键名\": 值}。")
        }

        var validated: [String: Any] = [:]
        for (key, rawValue) in rawDict {
            if rawValue is NSNull { continue }
            guard let field = fields.first(where: { $0.id == key }) else {
                throw ArgumentError(message: "所选快捷指令没有这个参数：\(key)")
            }
            validated[key] = try coerce(rawValue, for: field)
        }
        return validated
    }

    /// Read JSON text supplied by a Shortcuts text field or a magic variable.
    static func readText(_ text: String?, fields: [GuestShortcutField]) throws -> [String: Any] {
        guard let text else { return [:] }
        return try readData(Data(text.utf8), fields: fields)
    }

    /// Combine parameter files in list order. The last value wins for duplicate keys.

    /// Combine text items produced by the Shortcuts list editor (one JSON dictionary per item).

    /// Validate and combine the parameter list of one action. Each item must contain fields of that action only.
    static func mergeForAction(_ inputs: [String]?, fields: [GuestShortcutField]) throws -> [String: Any] {
        guard let inputs, !inputs.isEmpty else { return [:] }
        var merged: [String: Any] = [:]
        var origins: [String: Int] = [:]
        let knownIDs = Set(fields.map { $0.id })
        var labels: [String: String] = [:]
        for field in fields {
            labels[field.id] = field.label
        }

        for (index, input) in inputs.enumerated() {
            let rowNumber = index + 1
            let text = strippingLeadingBOM(input.trimmingCharacters(in: .whitespacesAndNewlines))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                throw ArgumentError(message: "参数列表的第 \(rowNumber) 项是空的，请选择前面「Guest App 参数」的结果，或删除这一项。")
            }
            guard let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data),
                  let dictionary = object as? [String: Any] else {
                throw ArgumentError(message: "参数列表的第 \(rowNumber) 项不是有效的 JSON 词典文本，请选择前面「Guest App 参数」的结果。")
            }
            for key in dictionary.keys where !(dictionary[key] is NSNull) {
                guard knownIDs.contains(key) else {
                    throw ArgumentError(message: "参数列表的第 \(rowNumber) 项包含不属于当前快捷指令的参数：\(key)。请检查是否选错了应用或快捷指令。")
                }
            }
            let row: [String: Any]
            do {
                row = try readData(data, fields: fields)
            } catch let error as ArgumentError {
                throw ArgumentError(message: "参数列表的第 \(rowNumber) 项：\(error.message)")
            }
            for key in row.keys {
                if let previous = origins[key] {
                    throw ArgumentError(message: "参数列表的第 \(rowNumber) 项与第 \(previous + 1) 项都设置了「\(labels[key] ?? key)」，同一个参数只放一项。")
                }
                origins[key] = index
            }
            merged.merge(row) { _, latest in latest }
        }
        return merged
    }

    /// Coerce values coming from Shortcuts Dictionary, Magic Variables, or choice dropdowns into canonical JSON types.
    static func coerce(_ raw: Any, for field: GuestShortcutField) throws -> Any {
        try coerce(raw, kind: field.kind, label: field.label)
    }

    private static func coerce(_ raw: Any, kind: GuestShortcutField.Kind, label: String) throws -> Any {
        let number = raw as? NSNumber
        let isBoolean = number.map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false

        switch kind {
        case .text:
            if let text = raw as? String { return text }
            if let url = raw as? URL { return url.absoluteString }
            if let number {
                return isBoolean ? (number.boolValue ? "true" : "false") : number.stringValue
            }
            throw ArgumentError(message: "「\(label)」需要文本。")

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
                throw ArgumentError(message: "「\(label)」需要包含协议头的有效网址（例如 https://...）。")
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
            throw ArgumentError(message: "「\(label)」需要整数。")

        case .decimal:
            if !isBoolean, let number, number.doubleValue.isFinite {
                return number.doubleValue
            }
            if let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = Double(text),
               parsed.isFinite {
                return parsed
            }
            throw ArgumentError(message: "「\(label)」需要数字。")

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
            throw ArgumentError(message: "「\(label)」需要布尔值（是/否、true/false、1/0）。")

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
                throw ArgumentError(message: "「\(label)」需要从可用选项中选择。")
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
            throw ArgumentError(message: "「\(label)」不支持取值「\(candidate)」，可选值：\(allowed)。")

        case .date:
            if let date = raw as? Date {
                return formattedISO8601(date)
            }
            if let text = raw as? String, let date = parseISO8601(text) {
                return formattedISO8601(date)
            }
            if !isBoolean, let number, number.doubleValue.isFinite {
                return formattedISO8601(Date(timeIntervalSince1970: normalizedUNIXSeconds(number.doubleValue)))
            }
            throw ArgumentError(message: "「\(label)」需要日期时间，例如 2026-11-30T17:00:00+08:00。")

        case .array(let member):
            let items: [Any]
            if let list = raw as? [Any] {
                items = list
            } else if let text = raw as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    items = []
                } else {
                    guard let data = trimmed.data(using: .utf8),
                          let parsed = try? JSONSerialization.jsonObject(with: data),
                          let list = parsed as? [Any] else {
                        throw ArgumentError(message: "「\(label)」需要 JSON 列表，例如 [\"A\", \"B\"]。")
                    }
                    items = list
                }
            } else {
                throw ArgumentError(message: "「\(label)」需要列表。")
            }
            var result: [Any] = []
            for (index, item) in items.enumerated() {
                if item is NSNull {
                    throw ArgumentError(message: "「\(label)」的第 \(index + 1) 项为空。")
                }
                do {
                    result.append(try coerce(item, kind: member, label: label))
                } catch let error as ArgumentError {
                    throw ArgumentError(message: "「\(label)」的第 \(index + 1) 项：\(error.message)")
                }
            }
            return result

        case .file:
            return try fileDescriptor(from: raw, label: label)

        case .entity:
            if let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
            if !isBoolean, let number {
                return number.stringValue
            }
            throw ArgumentError(message: "「\(label)」需要实体编号或名称。")

        case .unavailable(let reason):
            throw ArgumentError(message: "「\(label)」暂不支持传参：\(reason)。")
        }
    }

    static let maxPayloadBytes = 32 * 1024 * 1024

    /// Seconds and milliseconds are indistinguishable without a magnitude check;
    /// anything this large can only be a millisecond timestamp in practice.
    static func normalizedUNIXSeconds(_ value: Double) -> Double {
        abs(value) >= 100_000_000_000 ? value / 1000 : value
    }

    /// Replace parameter values with type/size hints so logs never persist user input.
    static func redactedParameters(_ values: [String: Any]) -> [String: String] {
        values.reduce(into: [:]) { result, entry in
            result[entry.key] = describeValue(entry.value)
        }
    }

    static func redactedSummary(_ values: [String: Any]) -> String {
        redactedParameters(values)
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: ",")
    }

    private static func describeValue(_ value: Any) -> String {
        switch value {
        case let text as String: return "string(\(text.count))"
        case is NSNumber: return "number"
        case is NSNull: return "null"
        case let list as [Any]: return "array(\(list.count))"
        case let dict as [String: Any]: return "dictionary(\(dict.count))"
        default: return String(describing: type(of: value))
        }
    }

    private static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static func formattedISO8601(_ date: Date) -> String {
        iso8601Formatter.string(from: date)
    }

    private static func parseISO8601(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Reason: ISO8601DateFormatter cannot parse every RFC 3339 combination
        // (fractional seconds + numeric offset fails in both option sets).
        if let date = try? Date(trimmed, strategy: .iso8601) { return date }
        if let date = iso8601Formatter.date(from: trimmed) { return date }
        let fallback = ISO8601DateFormatter()
        fallback.formatOptions = [.withInternetDateTime]
        return fallback.date(from: trimmed)
    }

    private static func fileDescriptor(from raw: Any, label: String) throws -> [String: Any] {
        var base64: String
        var filename = "input.bin"
        var typeIdentifier = "public.data"

        if let dictionary = raw as? [String: Any] {
            guard let encoded = dictionary["base64"] as? String else {
                throw ArgumentError(message: "「\(label)」需要包含 base64 文件的词典。")
            }
            base64 = encoded
            if let name = dictionary["filename"] as? String, !name.isEmpty {
                filename = (name as NSString).lastPathComponent
            }
            if let type = dictionary["typeIdentifier"] as? String, !type.isEmpty { typeIdentifier = type }
        } else if let text = raw as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("data:"),
               let comma = trimmed.firstIndex(of: ","),
               trimmed[..<comma].contains(";base64"),
               let decoded = Data(base64Encoded: String(trimmed[trimmed.index(after: comma)...])) {
                base64 = decoded.base64EncodedString()
            } else {
                base64 = trimmed
            }
        } else {
            throw ArgumentError(message: "「\(label)」需要文件内容的 Base64 文本。")
        }

        let compact = base64.filter { !$0.isWhitespace }
        guard !compact.isEmpty, let decoded = Data(base64Encoded: compact) else {
            throw ArgumentError(message: "「\(label)」需要文件内容的 Base64 文本。")
        }
        guard decoded.count <= maxPayloadBytes else {
            throw ArgumentError(message: "「\(label)」的文件超过 32MB 上限。")
        }
        return ["base64": compact, "filename": filename, "typeIdentifier": typeIdentifier]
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
               let defaultText = field.defaultValue {
                do {
                    resolved[field.id] = try coerce(defaultText, for: field)
                } catch {
                    // Reason: Tests compile this file without the logger; NSLog still
                    // reaches the unified log and never contains the default itself.
                    NSLog("[GuestShortcut] 默认值无法解析 key=%@，已忽略。", field.id)
                }
            }
            if checkRequired && field.isRequired,
               case .text = field.kind,
               let text = resolved[field.id] as? String,
               text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ArgumentError(message: "缺少必填参数：「\(field.label)」（键名：\(field.id)）。")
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
        let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        guard data.count <= maxPayloadBytes else {
            throw ArgumentError(message: "参数内容超过 32MB 上限。")
        }
        return data
    }

    /// Serialize parameters as JSON text so they can flow between Shortcuts actions as plain values.
    static func jsonString(_ values: [String: Any]) throws -> String {
        let data = try encodeJSON(values)
        guard let text = String(data: data, encoding: .utf8) else {
            throw ArgumentError(message: "无法编码参数文本。")
        }
        return text
    }

    @available(iOS 17.0, *)
    static func file(_ values: [String: Any], filename: String = "快捷指令参数.json") throws -> IntentFile {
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
              !rawData.isEmpty else {
            return nil
        }
        guard rawData.count <= GuestShortcutArguments.maxPayloadBytes else {
            return .failure(ArgumentError(message: "应用返回的结果超过 32MB 上限。"))
        }
        guard let parsed = try? JSONSerialization.jsonObject(with: rawData),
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
                return .failure(ArgumentError(message: "应用返回了文件，但内容已丢失。"))
            }
            guard fileBytes.count <= GuestShortcutArguments.maxPayloadBytes else {
                return .failure(ArgumentError(message: "应用返回的文件超过 32MB 上限。"))
            }
            let typeID = (dict["typeIdentifier"] as? String) ?? ""
            let utType = UTType(typeID) ?? .data
            let defaultName = utType.preferredFilenameExtension.map { "output.\($0)" } ?? "output"
            let filename = (dict["filename"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? defaultName
            return .success(IntentFile(data: fileBytes, filename: filename, type: utType))

        case "text":
            guard let textValue = dict["value"] as? String else {
                return .failure(ArgumentError(message: "应用返回的文本结果为空。"))
            }
            return .success(IntentFile(data: Data(textValue.utf8), filename: "output.txt", type: .plainText))

        case "json":
            guard let payload = dict["value"], !(payload is NSNull), JSONSerialization.isValidJSONObject(payload) else {
                return .failure(ArgumentError(message: "应用返回的 JSON 结果无效。"))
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
