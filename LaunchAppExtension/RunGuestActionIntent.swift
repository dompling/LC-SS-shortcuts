import AppIntents
import Foundation
import UniformTypeIdentifiers

@available(iOS 17.0, *)
struct RunGuestActionIntent: AppIntent {
    static let title: LocalizedStringResource = "运行应用动作"
    static let description = IntentDescription("在所选 LiveContainer 应用或内置组件中执行快捷指令动作，支持直接接收系统「词典」、「设置应用动作参数」或「准备应用动作参数」输出，并返回结构化结果。")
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
        title: "启动应用执行",
        description: "开启后会自动唤起目标应用执行动作并等待结构化结果返回。",
        default: true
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

    func perform() async throws -> some IntentResult & ReturnsValue<GuestActionResultEntity> {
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

        let result = try await GuestShortcutBridge.execute(
            app: chosenApp,
            action: chosenAction,
            parameters: resolvedParameters,
            launchAppIfNeeded: launchAppIfNeeded
        )
        return .result(value: result)
    }
}
