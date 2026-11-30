import AppIntents
import Foundation
import UniformTypeIdentifiers

@available(iOS 17.0, *)
struct RunGuestActionIntent: AppIntent {
    static let title: LocalizedStringResource = "执行应用操作"
    static let description = IntentDescription("选择应用和它提供的操作，然后实际执行并取得结果。\n先用「Guest App 参数」准备输入内容；有多个参数时，用「Guest App 合并参数」汇总。将参数或合并结果选为本步骤的「传给操作的参数」。不需要输入时留空即可。\n返回的文本、图片或文件可以交给后续步骤使用；词典或列表以 JSON 文件返回。有些操作只完成任务，没有返回内容。")
    static let openAppWhenRun = false

    @Parameter(title: "应用")
    var app: GuestAppOption

    @Parameter(title: "操作", query: RunActionQuery())
    var action: GuestActionOption

    @Parameter(
        title: "传给操作的参数",
        description: "选择前面「Guest App 参数」或「Guest App 合并参数」的结果。也可使用系统「词典」，键名按填写项目中的「词典键名」填写。没有要传入的内容时留空。",
        supportedTypeIdentifiers: ["public.json", "public.plain-text"]
    )
    var parameters: IntentFile?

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
    @Parameter(title: "选项") var choice: String?

    static var parameterSummary: some ParameterSummary {
        Summary("在\(\.$app)中执行\(\.$action)") {
            \.$parameters
            \.$promptMissing
            \.$launchAppIfNeeded
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile?> {
        guard let chosenApp = GuestShortcutOptions.app(withID: app.id),
              let chosenAction = chosenApp.actions.first(where: { $0.id == action.id }) else {
            throw ArgumentError(message: "所选应用或操作已变化，请重新选择。")
        }

        var values = try GuestShortcutArguments.read(parameters, fields: chosenAction.fields)

        if promptMissing {
            for field in chosenAction.fields where field.isRequired && values[field.id] == nil {
                values[field.id] = try await GuestShortcutPromptHelper.requestFieldValue(
                    field,
                    textParam: $text,
                    integerParam: $integer,
                    decimalParam: $decimal,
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
