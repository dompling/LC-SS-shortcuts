import AppIntents
import Foundation

@available(iOS 17.0, *)
struct SetGuestArgumentIntent: AppIntent {
    static let title: LocalizedStringResource = "Guest App 参数"
    static let description = IntentDescription("为 Guest App 的一个快捷指令准备一个参数，例如搜索词、次数、网址、日期或列表。\n有固定选项时用「从列表选择」，文本、数字、网址、日期或列表用「直接填写」，两项只填一项。\n把结果交给「Guest App 快捷指令」的「参数列表」，每项填一个参数。")
    static let openAppWhenRun = false

    @Parameter(title: "应用")
    var app: GuestAppOption

    @Parameter(title: "快捷指令", query: SetParamActionQuery())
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

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let chosenAction = GuestShortcutOptions.action(appID: app.id, actionID: action.id) else {
            throw ArgumentError(message: "应用或快捷指令已变化，请重新选择。")
        }
        guard field.actionID == chosenAction.id,
              let targetField = chosenAction.fields.first(where: { $0.id == field.fieldKey }) else {
            throw ArgumentError(message: "所选填写项目不属于当前快捷指令，请重新选择。")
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
        } else if let normalizedText {
            values[targetField.id] = try GuestShortcutArguments.coerce(normalizedText, for: targetField)
        } else {
            throw ArgumentError(message: "请为「\(targetField.label)」从列表选择一个值，或在「直接填写」中输入内容。")
        }

        let kindName = values[targetField.id].map { String(describing: type(of: $0)) } ?? "nil"
        GuestShortcutLogger.log(
            "SetArg",
            "设置参数 app=\(app.name) action=\(action.name) key=\(targetField.id) kind=\(kindName)"
        )
        return .result(value: try GuestShortcutArguments.jsonString(values))
    }
}
