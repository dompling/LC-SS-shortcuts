import AppIntents
import Foundation
import UniformTypeIdentifiers

@available(iOS 17.0, *)
struct SetGuestArgumentIntent: AppIntent {
    static let title: LocalizedStringResource = "设置应用动作参数"
    static let description = IntentDescription("在编辑快捷指令时填好一个参数，或使用前面操作的结果作为参数值。\n先选择应用、动作和参数。对于选项或是/否开关，填写「选项值」；对于文本、数字或网址，填写「参数值」。两项只填一项。\n需要填写多个参数时，可连续添加本操作，并将上一步的输出选为下一步的「已有参数」。最后添加「运行应用动作」，将合并后的输出选为它的「参数」。本操作只填写参数，不执行应用动作。")
    static let openAppWhenRun = false

    @Parameter(title: "应用")
    var app: GuestAppOption

    @Parameter(title: "动作", query: SetParamActionQuery())
    var action: GuestActionOption

    @Parameter(title: "参数", query: SetParamFieldQuery())
    var field: GuestFieldOption

    @Parameter(
        title: "选项值",
        description: "参数是固定选项或是/否开关时，在这里选择，并将「参数值」留空。",
        query: SetParamChoiceQuery()
    )
    var choice: GuestChoiceOption?

    @Parameter(
        title: "参数值",
        description: "参数是文本、整数、数字或网址时，在这里填写，也可选择前面操作的结果作为变量。填写后请将「选项值」留空。"
    )
    var value: String?

    @Parameter(
        title: "已有参数",
        description: "可选。选择上一步填写的参数或系统「词典」的输出。本次填写的参数会合并进去；同名参数会被本次的值覆盖。请使用同一应用、同一动作的参数。",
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
