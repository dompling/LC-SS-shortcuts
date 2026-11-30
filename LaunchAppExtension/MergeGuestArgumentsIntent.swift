import AppIntents
import Foundation

@available(iOS 17.0, *)
struct MergeGuestArgumentsIntent: AppIntent {
    static let title: LocalizedStringResource = "Guest App 合并参数"
    static let description = IntentDescription("将前面多个「Guest App 参数」的结果合并到一起。\n在「参数列表」中点「＋」逐项添加，并选择前面已经准备好的参数结果。请选择同一应用、同一操作的参数；同一个参数重复出现时，以列表中后添加的值为准。\n将合并结果交给「执行应用操作」的「传给操作的参数」。本步骤只合并参数，不执行应用操作。")
    static let openAppWhenRun = false

    @Parameter(
        title: "参数列表",
        description: "点「＋」添加一项，再选择前面「Guest App 参数」的结果。重复添加可合并多个参数。",
        default: [],
        supportedTypeIdentifiers: ["public.json", "public.plain-text"]
    )
    var parameters: [IntentFile]

    static var parameterSummary: some ParameterSummary {
        Summary("合并\(\.$parameters)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let values = try GuestShortcutArguments.mergeData(parameters.map(\.data))
        return .result(value: try GuestShortcutArguments.file(values, filename: "Guest App 合并参数.json"))
    }
}
