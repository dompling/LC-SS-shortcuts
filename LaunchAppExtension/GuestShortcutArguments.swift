import Foundation
import CoreFoundation
import AppIntents
import UniformTypeIdentifiers

struct ArgumentError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@available(iOS 17.0, *)
enum GuestShortcutArguments {
    static func read(_ input: IntentFile?, fields: [GuestShortcutField]) throws -> [String: Any] {
        guard let input else { return [:] }
        guard let values = try JSONSerialization.jsonObject(with: input.data) as? [String: Any] else {
            throw ArgumentError(message: "已有参数需要一个词典。")
        }
        for (key, value) in values {
            guard let field = fields.first(where: { $0.id == key }) else {
                throw ArgumentError(message: "所选动作没有这个参数：\(key)")
            }
            let number = value as? NSNumber
            let isBoolean = number.map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
            let valid: Bool
            switch field.kind {
            case .text, .url: valid = value is String
            case .integer:
                valid = !isBoolean && number.flatMap { Int(exactly: $0) } != nil
            case .decimal: valid = !isBoolean && number?.doubleValue.isFinite == true
            case .boolean: valid = isBoolean
            case .choice(let choices): valid = choices.contains { $0.id == value as? String }
            case .unavailable(let reason): throw ArgumentError(message: "\(field.label)：\(reason)")
            }
            guard valid else { throw ArgumentError(message: "\(field.label)需要\(field.kind.description)。") }
        }
        return values
    }

    static func file(_ values: [String: Any]) throws -> IntentFile {
        let data = try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys])
        return IntentFile(data: data, filename: "动作参数.json", type: .json)
    }
}
