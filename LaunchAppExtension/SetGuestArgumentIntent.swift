import AppIntents
import Foundation
import UniformTypeIdentifiers

@available(iOS 17.0, *)
struct SetGuestArgumentIntent: AppIntent {
    static let title: LocalizedStringResource = "设置应用动作参数"
    static let description = IntentDescription("静默无弹窗为所选应用动作设置单个参数，支持直接下拉选择枚举和布尔开关，无需手写 JSON。可连续串联多个步骤后传给「运行应用动作」。")
    static let openAppWhenRun = false

    @Parameter(title: "应用")
    var app: GuestAppOption

    @Parameter(title: "动作", query: SetParamActionQuery())
    var action: GuestActionOption

    @Parameter(title: "参数", query: SetParamFieldQuery())
    var field: GuestFieldOption

    @Parameter(
        title: "选项值",
        description: "当所选参数为枚举选项或布尔开关时，可直接在此下拉选择。",
        query: SetParamChoiceQuery()
    )
    var choice: GuestChoiceOption?

    @Parameter(
        title: "参数值",
        description: "文本、整数、数字或网址直接填写，或连线快捷指令魔法变量。"
    )
    var value: String?

    @Parameter(
        title: "已有参数",
        description: "可连线上一步「设置应用动作参数」或系统「词典」的输出以合并多个参数。",
        supportedTypeIdentifiers: ["public.json", "public.plain-text"]
    )
    var supplied: IntentFile?

    static var parameterSummary: some ParameterSummary {
        Summary("设置\(\.$app)的\(\.$action)参数\(\.$field)") {
            \.$choice
            \.$value
            \.$supplied
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        guard let chosenAction = GuestShortcutOptions.action(appID: app.id, actionID: action.id) else {
            throw ArgumentError(message: "应用或动作已变化，请重新选择。")
        }
        guard field.actionID == chosenAction.id,
              let targetField = chosenAction.fields.first(where: { $0.id == field.fieldKey }) else {
            throw ArgumentError(message: "所选参数不属于当前动作，请重新选择参数。")
        }

        var values = try GuestShortcutArguments.read(supplied, fields: chosenAction.fields)
        let normalizedText = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTextValue = (value != nil && !(normalizedText?.isEmpty == true && choice != nil))

        if let choice, hasTextValue {
            _ = choice
            throw ArgumentError(message: "参数「\(targetField.label)」同时填写了「选项值」与「参数值」，请仅保留其中一项。")
        }

        if let choice {
            guard choice.fieldID == field.id else {
                throw ArgumentError(message: "所选选项值不属于当前参数，请重新选择。")
            }
            values[targetField.id] = try GuestShortcutArguments.coerce(choice.value, for: targetField)
        } else if let value {
            values[targetField.id] = try GuestShortcutArguments.coerce(value, for: targetField)
        } else {
            throw ArgumentError(message: "请为「\(targetField.label)」选择选项值或填写参数值。")
        }

        GuestShortcutLogger.log("SetArg", "设置参数 app=\(app.name) action=\(action.name) key=\(targetField.id) val=\(values[targetField.id] ?? "nil")")
        return .result(value: try GuestShortcutArguments.file(values))
    }
}
