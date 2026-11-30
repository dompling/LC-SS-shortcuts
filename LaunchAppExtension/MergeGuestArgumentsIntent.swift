import AppIntents
import Foundation

@available(iOS 17.0, *)
struct MergeGuestArgumentsIntent: AppIntent {
    static let title: LocalizedStringResource = "Guest App 合并参数"
    static let description = IntentDescription("将前面多个「Guest App 参数」的结果合并到一起。\n在「参数列表」中点「＋」逐项添加，并选择前面已经准备好的参数结果。请选择同一应用、同一快捷指令的参数；同一个参数重复出现时，以列表中后添加的值为准。\n将合并结果交给「Guest App 快捷指令」的「参数」。本步骤只合并参数，不执行快捷指令。")
    static let openAppWhenRun = false

    @Parameter(
        title: "参数列表",
        description: "点「＋」添加一项，再选择前面「Guest App 参数」的结果。每一项应是一段 JSON 文本；重复添加可合并多个参数。",
        default: []
    )
    var parameters: [String]

    static var parameterSummary: some ParameterSummary {
        Summary("合并\(\.$parameters)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let values = try GuestShortcutArguments.mergeText(parameters)
        return .result(value: try GuestShortcutArguments.jsonString(values))
    }
}
