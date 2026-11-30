import AppIntents
import Foundation
import UniformTypeIdentifiers

@available(iOS 17.0, *)
struct SetGuestArgumentIntent: AppIntent {
    static let title: LocalizedStringResource = "Guest App 参数"
    static let description = IntentDescription("为 Guest App 的一个操作准备一个参数，例如搜索词、次数或网址。\n有固定选项时用「从列表选择」，文本、数字或网址用「直接填写」，两项只填一项。\n只需一个参数时，可直接将结果交给「执行应用操作」。需要多个参数时，分别添加本步骤，再用「Guest App 合并参数」汇总。")
    static let openAppWhenRun = false

    @Parameter(title: "应用")
    var app: GuestAppOption

    @Parameter(title: "操作", query: SetParamActionQuery())
    var action: GuestActionOption

    @Parameter(title: "要填写的项目", query: SetParamFieldQuery())
    var field: GuestFieldOption

    @Parameter(
        title: "从列表选择",
        description: "有固定选项或是/否开关时，在这里选择。「直接填写」请留空。",
        query: SetParamChoiceQuery()
    )
    var choice: GuestChoiceOption?

    @Parameter(
        title: "直接填写",
        description: "输入文本、数字或网址，也可使用前面步骤的结果作为变量。「从列表选择」请留空。"
    )
    var value: String?

    static var parameterSummary: some ParameterSummary {
        Summary("为\(\.$app)的\(\.$action)填写\(\.$field)") {
            \.$choice
            \.$value
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        guard let chosenAction = GuestShortcutOptions.action(appID: app.id, actionID: action.id) else {
            throw ArgumentError(message: "应用或操作已变化，请重新选择。")
        }
        guard field.actionID == chosenAction.id,
              let targetField = chosenAction.fields.first(where: { $0.id == field.fieldKey }) else {
            throw ArgumentError(message: "所选填写项目不属于当前操作，请重新选择。")
        }

        var values: [String: Any] = [:]
        let normalizedText = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTextValue = (value != nil && !(normalizedText?.isEmpty == true && choice != nil))

        if let choice, hasTextValue {
            _ = choice
            throw ArgumentError(message: "「\(targetField.label)」同时使用了「从列表选择」和「直接填写」，请只保留其中一项。")
        }

        if let choice {
            guard choice.fieldID == field.id else {
                throw ArgumentError(message: "所选值不属于当前填写项目，请重新选择。")
            }
            values[targetField.id] = try GuestShortcutArguments.coerce(choice.value, for: targetField)
        } else if let value {
            values[targetField.id] = try GuestShortcutArguments.coerce(value, for: targetField)
        } else {
            throw ArgumentError(message: "请为「\(targetField.label)」从列表选择一个值，或在「直接填写」中输入内容。")
        }

        GuestShortcutLogger.log("SetArg", "设置参数 app=\(app.name) action=\(action.name) key=\(targetField.id) val=\(values[targetField.id] ?? "nil")")
        return .result(value: try GuestShortcutArguments.file(values))
    }
}
