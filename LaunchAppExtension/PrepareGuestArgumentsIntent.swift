import AppIntents
import Foundation
import UniformTypeIdentifiers

@available(iOS 17.0, *)
struct PrepareGuestArgumentsIntent: AppIntent {
    static let title: LocalizedStringResource = "准备应用动作参数"
    static let description = IntentDescription("读取所选动作声明的参数。仅询问勾选的项目，结果可交给下一步的「从输入中获取词典」。")
    static let openAppWhenRun = false

    @Parameter(title: "应用") var app: GuestAppOption
    @Parameter(title: "动作") var action: GuestActionOption
    @Parameter(title: "已有参数", description: "可接上一步的词典或 JSON 文件。键使用动作的参数标识。") var supplied: IntentFile?
    @Parameter(title: "要填写的参数") var fields: [GuestFieldOption]?

    // Resolution dialogs are named after the guest field at runtime.
    @Parameter(title: "文本") var text: String?
    @Parameter(title: "整数") var integer: Int?
    @Parameter(title: "数字") var decimal: Double?
    @Parameter(title: "选项") var choice: String?

    static var parameterSummary: some ParameterSummary {
        Summary("准备\(\.$app)的\(\.$action)参数") {
            \.$fields
            \.$supplied
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        guard let chosen = GuestShortcutOptions.apps().first(where: { $0.id == app.id })?.actions.first(where: { $0.id == action.id }) else {
            throw ArgumentError(message: "应用或动作已变化，请重新选择。")
        }
        let selected = Set((fields ?? []).map(\.id))
        let matching = chosen.fields.filter { selected.contains(GuestFieldOption(action: chosen, field: $0).id) }
        guard matching.count == selected.count else {
            throw ArgumentError(message: "所选参数属于其他动作或已经变更，请重新选择参数。")
        }
        var values = try GuestShortcutArguments.read(supplied, fields: chosen.fields)
        for field in matching where values[field.id] == nil {
            let prompt = IntentDialog("\(field.label)")
            switch field.kind {
            case .text, .url:
                values[field.id] = try await $text.requestValue(prompt)
            case .integer:
                values[field.id] = try await $integer.requestValue(prompt)
            case .decimal:
                values[field.id] = try await $decimal.requestValue(prompt)
            case .boolean:
                let answer = try await $choice.requestDisambiguation(among: ["是", "否"], dialog: prompt)
                values[field.id] = answer == "是"
            case .choice(let options):
                let labels = options.map { option in
                    options.filter { $0.label == option.label }.count > 1 ? "\(option.label)（\(option.id)）" : option.label
                }
                let answer = try await $choice.requestDisambiguation(among: labels, dialog: prompt)
                guard let index = labels.firstIndex(of: answer) else { throw ArgumentError(message: "所选选项已失效。") }
                values[field.id] = options[index].id
            case .unavailable(let reason):
                throw ArgumentError(message: "\(field.label)：\(reason)")
            }
        }
        let file = try GuestShortcutArguments.file(values)
        return .result(value: file)
    }
}
