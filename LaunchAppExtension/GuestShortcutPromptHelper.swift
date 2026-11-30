import AppIntents
import Foundation

@available(iOS 17.0, *)
enum GuestShortcutPromptHelper {
    static func requestFieldValue(
        _ field: GuestShortcutField,
        textParam: IntentParameter<String?>,
        integerParam: IntentParameter<Int?>,
        decimalParam: IntentParameter<Double?>,
        choiceParam: IntentParameter<String?>
    ) async throws -> Any {
        let prompt = IntentDialog("\(field.label)")
        switch field.kind {
        case .text:
            return try await textParam.requestValue(prompt)
        case .url:
            let raw = try await textParam.requestValue(prompt)
            return try GuestShortcutArguments.coerce(raw, for: field)
        case .integer:
            return try await integerParam.requestValue(prompt)
        case .decimal:
            return try await decimalParam.requestValue(prompt)
        case .boolean:
            let answer = try await choiceParam.requestDisambiguation(among: ["是", "否"], dialog: prompt)
            return answer == "是"
        case .choice(let options):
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
