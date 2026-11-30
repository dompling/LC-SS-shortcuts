import AppIntents
import Foundation
import UniformTypeIdentifiers

@available(iOS 17.0, *)
struct RunGuestActionIntent: AppIntent {
    static let title: LocalizedStringResource = "运行应用动作"
    static let description = IntentDescription("执行所选应用提供的快捷指令动作。\n需要填写参数时，可先添加「设置应用动作参数」或「准备应用动作参数」，再把它的输出选为本操作的「参数」。不需要参数时留空即可。\n应用返回的文本、图片或文件可交给后续操作使用；词典或列表会以 JSON 文件返回。有些动作只执行任务，不返回内容。")
    static let openAppWhenRun = false

    @Parameter(title: "应用")
    var app: GuestAppOption

    @Parameter(title: "动作", query: RunActionQuery())
    var action: GuestActionOption

    @Parameter(
        title: "参数",
        description: "选择前面「设置应用动作参数」「准备应用动作参数」或系统「词典」操作的输出。使用词典时，键名请按参数列表中显示的「词典键名」填写。没有要传入的参数时留空。",
        supportedTypeIdentifiers: ["public.json", "public.plain-text"]
    )
    var parameters: IntentFile?

    @Parameter(
        title: "运行时补填必填参数",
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
        Summary("在\(\.$app)中运行\(\.$action)") {
            \.$parameters
            \.$promptMissing
            \.$launchAppIfNeeded
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile?> {
        guard let chosenApp = GuestShortcutOptions.app(withID: app.id),
              let chosenAction = chosenApp.actions.first(where: { $0.id == action.id }) else {
            throw ArgumentError(message: "所选应用或动作已变化，请重新选择。")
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
