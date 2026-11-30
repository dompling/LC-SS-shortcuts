import AppIntents
import Foundation

@available(iOS 17.0, *)
enum GuestShortcutPromptHelper {
    static func requestFieldValue(
        _ field: GuestShortcutField,
        textParam: IntentParameter<String?>,
        integerParam: IntentParameter<Int?>,
        decimalParam: IntentParameter<Double?>,
        dateParam: IntentParameter<Date?>,
        choiceParam: IntentParameter<String?>
    ) async throws -> Any {
        let prompt = IntentDialog("\(field.label)")
        // Reason: a single slot serves every field of the same kind. Clearing it before
        // each request forces a fresh prompt instead of reusing the previous answer.
        switch field.kind {
        case .text:
            textParam.wrappedValue = nil
            return try await textParam.requestValue(prompt)
        case .url, .array, .entity:
            textParam.wrappedValue = nil
            let raw = try await textParam.requestValue(prompt)
            return try GuestShortcutArguments.coerce(raw, for: field)
        case .date:
            dateParam.wrappedValue = nil
            // Reason: the prompt hands back a native Date, which JSONSerialization cannot encode.
            // Normalize it to the same ISO 8601 text the other date paths produce.
            let date = try await dateParam.requestValue(prompt)
            return try GuestShortcutArguments.coerce(date, for: field)
        case .file:
            throw ArgumentError(message: "「\(field.label)」是文件参数，请在「参数列表」中提供 Base64 内容。")
        case .integer:
            integerParam.wrappedValue = nil
            return try await integerParam.requestValue(prompt)
        case .decimal:
            decimalParam.wrappedValue = nil
            return try await decimalParam.requestValue(prompt)
        case .boolean:
            choiceParam.wrappedValue = nil
            let answer = try await choiceParam.requestDisambiguation(among: ["是", "否"], dialog: prompt)
            return answer == "是"
        case .choice(let options):
            choiceParam.wrappedValue = nil
            let labels = options.map { option in
                options.filter { $0.label == option.label }.count > 1
                    ? "\(option.label)（\(option.id)）"
                    : option.label
            }
            let answer = try await choiceParam.requestDisambiguation(among: labels, dialog: prompt)
            guard let index = labels.firstIndex(of: answer) else {
                throw ArgumentError(message: "所选选项已失效。")
            }
            return options[index].id
        case .unavailable(let reason):
            throw ArgumentError(message: "「\(field.label)」：\(reason)")
        }
    }
}
