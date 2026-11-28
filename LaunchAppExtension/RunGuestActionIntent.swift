import AppIntents
import Foundation
import UniformTypeIdentifiers

@available(iOS 17.0, *)
struct RunGuestActionIntent: AppIntent {
    static let title: LocalizedStringResource = "运行应用动作"
    static let description = IntentDescription("在所选 LiveContainer 应用或内置组件中执行快捷指令动作，并将目标应用的原始返回结果（文本、文件、图片、词典或无返回）原样透传给快捷指令。")
    static let openAppWhenRun = false

    @Parameter(title: "应用")
    var app: GuestAppOption

    @Parameter(title: "动作", query: RunActionQuery())
    var action: GuestActionOption

    @Parameter(
        title: "参数",
        description: "可连线系统「词典」、「设置应用动作参数」或「准备应用动作参数」的输出。",
        supportedTypeIdentifiers: ["public.json", "public.plain-text"]
    )
    var parameters: IntentFile?

    @Parameter(
        title: "缺参时询问",
        description: "开启后，若必填参数缺失会在运行时按类型弹窗询问；关闭则在后台静默校验。",
        default: false
    )
    var promptMissing: Bool

    @Parameter(
        title: "前台打开应用",
        description: "开启时会切到目标应用前台界面执行；关闭时优先通过 LiveProcess 在后台静默执行并返回结果（动作本身要求打开界面的除外）。",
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
