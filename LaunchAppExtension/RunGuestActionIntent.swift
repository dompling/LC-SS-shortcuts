import AppIntents
import Foundation

@available(iOS 17.0, *)
struct RunGuestActionIntent: AppIntent {
    static let title: LocalizedStringResource = "Guest App 快捷指令"
    static let description = IntentDescription("选择一个应用和它的一个快捷指令，然后实际执行并取得结果。\n先用「Guest App 参数」准备输入内容；有多个参数时，点「参数列表」下方的「＋」逐项添加前面「Guest App 参数」的结果，每项设置一个字段，同一个字段只放一项。一个动作只对应一个应用的一个快捷指令；多个应用请分别添加动作。不需要输入时留空即可。\n返回的文本、图片或文件可以交给后续步骤使用；词典或列表以 JSON 文件返回。有些快捷指令只完成任务，没有返回内容。")
    static let openAppWhenRun = false

    @Parameter(title: "应用")
    var app: GuestAppOption

    @Parameter(title: "快捷指令", query: RunActionQuery())
    var action: GuestActionOption

    @Parameter(
        title: "参数列表",
        description: "点「＋」逐项选择前面「Guest App 参数」的结果；每项设置一个字段，同一个字段只放一项，重复添加会报错。每项是一段 JSON 词典文本。没有要传入的内容时留空。"
    )
    var parameters: [String]?

    @Parameter(
        title: "缺少必填项时询问",
        description: "开启后，运行快捷指令时会询问尚未填写的必填参数。关闭后，缺少必填参数会报错并停止，不会弹窗询问。",
        default: false
    )
    var promptMissing: Bool

    @Parameter(
        title: "在前台运行",
        description: "开启后会打开目标应用再执行。关闭后先尝试在后台执行；若后台无法启动或动作要求显示界面，仍会打开应用。内置 SideStore 的动作会打开 SideStore。",
        default: false
    )
    var launchAppIfNeeded: Bool

    // Runtime resolution slots used only when promptMissing == true.
    @Parameter(title: "文本") var text: String?
    @Parameter(title: "整数") var integer: Int?
    @Parameter(title: "数字") var decimal: Double?
    @Parameter(title: "日期") var date: Date?
    @Parameter(title: "选项") var choice: String?

    static var parameterSummary: some ParameterSummary {
        Summary("执行\(\.$app)的\(\.$action)") {
            \.$parameters
            \.$promptMissing
            \.$launchAppIfNeeded
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile?> {
        guard let chosenApp = GuestShortcutOptions.app(withID: app.id),
              let chosenAction = chosenApp.actions.first(where: { $0.id == action.id }) else {
            throw ArgumentError(message: "所选应用或快捷指令已变化，请重新选择。")
        }

        var values = try GuestShortcutArguments.mergeForAction(parameters, fields: chosenAction.fields)

        if promptMissing {
            for field in chosenAction.fields where field.isRequired && field.kind.isEditable && values[field.id] == nil {
                values[field.id] = try await GuestShortcutPromptHelper.requestFieldValue(
                    field,
                    textParam: $text,
                    integerParam: $integer,
                    decimalParam: $decimal,
                    dateParam: $date,
                    choiceParam: $choice
                )
            }
        }

        let resolvedParameters = try GuestShortcutArguments.finalize(
            values,
            fields: chosenAction.fields,
            checkRequired: true
        )

        let rawOutput = try await GuestShortcutBridge.execute(
            app: chosenApp,
            action: chosenAction,
            parameters: resolvedParameters,
            launchAppIfNeeded: launchAppIfNeeded
        )
        return .result(value: rawOutput)
    }
}
