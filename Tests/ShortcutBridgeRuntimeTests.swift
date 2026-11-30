import AppIntents
import Foundation

struct RuntimeComputedValueResult: IntentResult, ReturnsValue {
    var value: String? { "computed output" }
}

struct RuntimeComputedValueIntent: AppIntent {
    static var title: LocalizedStringResource = "Computed value"
    func perform() async throws -> RuntimeComputedValueResult { RuntimeComputedValueResult() }
}

struct RuntimeDialogIntent: AppIntent {
    static var title: LocalizedStringResource = "Dialog"
    func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: "dialog output") }
}

struct RuntimeStoredDialogResult: IntentResult, ProvidesDialog {
    var value: Never? { nil }
    let dialog: IntentDialog?
}

struct RuntimeStoredDialogIntent: AppIntent {
    static var title: LocalizedStringResource = "Stored custom dialog"
    func perform() async throws -> RuntimeStoredDialogResult { RuntimeStoredDialogResult(dialog: "stored dialog") }
}

struct RuntimeEmptyIntent: AppIntent {
    static var title: LocalizedStringResource = "Empty"
    func perform() async throws -> some IntentResult { .result() }
}

struct RuntimeOptionalValueResult: IntentResult, ReturnsValue {
    var value: String?? { .some(nil) }
}

struct RuntimeOptionalValueIntent: AppIntent {
    static var title: LocalizedStringResource = "Optional value"
    func perform() async throws -> RuntimeOptionalValueResult { RuntimeOptionalValueResult() }
}

struct RuntimeDateParameterIntent: AppIntent {
    static var title: LocalizedStringResource = "Date parameter"
    @Parameter(title: "When") var when: Date?
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let when else { return .result(value: "nil") }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return .result(value: formatter.string(from: when))
    }
}

struct RuntimeArrayParameterIntent: AppIntent {
    static var title: LocalizedStringResource = "Array parameter"
    @Parameter(title: "Tags") var tags: [String]?
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: tags?.joined(separator: "|") ?? "nil")
    }
}

struct RuntimeFileParameterIntent: AppIntent {
    static var title: LocalizedStringResource = "File parameter"
    @Parameter(title: "Doc") var doc: IntentFile?
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let doc else { return .result(value: "nil") }
        return .result(value: "\(doc.filename):\(doc.data.count)")
    }
}

struct RuntimeLastIntent: AppIntent {
    static var title: LocalizedStringResource = "Last"
    @Parameter(title: "Message", default: "unassigned") var message: String
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: message) }
}

struct RuntimeMiddleIntent: AppIntent {
    static var title: LocalizedStringResource = "Middle"
    @Parameter(title: "Message", default: "unassigned") var message: String
    func perform() async throws -> IntentResultContainer<Never, RuntimeLastIntent, Never, Never> {
        let next = RuntimeLastIntent()
        next.message = message + " final"
        return .result(opensIntent: next)
    }
}

struct RuntimeFirstIntent: AppIntent {
    static var title: LocalizedStringResource = "First"
    func perform() async throws -> IntentResultContainer<Never, RuntimeMiddleIntent, Never, Never> {
        let next = RuntimeMiddleIntent()
        next.message = "assigned"
        return .result(opensIntent: next)
    }
}

struct RuntimeStoredChainResult: IntentResult, OpensIntent {
    typealias OpensAppIntent = RuntimeLastIntent
    var value: Never? { nil }
    let opensIntent: RuntimeLastIntent?
}

struct RuntimeStoredChainIntent: AppIntent {
    static var title: LocalizedStringResource = "Stored custom chain"
    func perform() async throws -> RuntimeStoredChainResult {
        let next = RuntimeLastIntent()
        next.message = "stored assignment"
        return RuntimeStoredChainResult(opensIntent: next)
    }
}

struct RuntimeStoredFallbackChainResult: IntentResult, OpensIntent {
    typealias OpensAppIntent = RuntimeLastIntent
    var value: Never? { nil }
    let opensIntent: RuntimeLastIntent? = nil
    let anyOpensIntent: RuntimeLastIntent?
}

struct RuntimeStoredFallbackChainIntent: AppIntent {
    static var title: LocalizedStringResource = "Stored fallback chain"
    func perform() async throws -> RuntimeStoredFallbackChainResult {
        let next = RuntimeLastIntent()
        next.message = "fallback assignment"
        return RuntimeStoredFallbackChainResult(anyOpensIntent: next)
    }
}

@available(macOS 15.2, iOS 18.2, *)
struct RuntimeErasedChainIntent: AppIntent {
    static var title: LocalizedStringResource = "Type erased chain"
    func perform() async throws -> IntentResultContainer<Never, Never, Never, Never> {
        let next = RuntimeLastIntent()
        next.message = "erased assignment"
        return .result(opensIntent: next)
    }
}

actor RuntimeInvocationCounts {
    static let shared = RuntimeInvocationCounts()
    private var counts: [String: Int] = [:]
    func increment(_ key: String) { counts[key, default: 0] += 1 }
    func count(_ key: String) -> Int { counts[key, default: 0] }
}

struct RuntimeRecordsEffectIntent: AppIntent {
    static var title: LocalizedStringResource = "Records effect"
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        await RuntimeInvocationCounts.shared.increment("effect")
        return .result(value: "second value")
    }
}

struct RuntimeValueAndChainIntent: AppIntent {
    static var title: LocalizedStringResource = "Value and chain"
    func perform() async throws -> IntentResultContainer<String, RuntimeRecordsEffectIntent, Never, Never> {
        .result(value: "first value", opensIntent: RuntimeRecordsEffectIntent())
    }
}

struct RuntimeLoopIntent: AppIntent {
    static var title: LocalizedStringResource = "Loop"
    func perform() async throws -> IntentResultContainer<Never, RuntimeLoopIntent, Never, Never> {
        .result(opensIntent: RuntimeLoopIntent())
    }
}

struct RuntimeDependencyService: Sendable {
    let message: String
}

struct RuntimeTypedDependencyService: Sendable {
    let message: String
}

struct RuntimeTypedDependencyIntent: AppIntent {
    static var title: LocalizedStringResource = "Dependency keyed by type"
    @AppDependency var service: RuntimeTypedDependencyService
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: service.message) }
}

class RuntimeDependencyBase: @unchecked Sendable {
    @AppDependency(key: "runtime-inherited") var service: RuntimeDependencyService
}

final class RuntimeInheritedDependencyIntent: RuntimeDependencyBase, AppIntent, @unchecked Sendable {
    static var title: LocalizedStringResource = "Inherited dependency"
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        // Report missing preparation before accessing the framework's fatal uninitialized getter.
        guard await RuntimeInvocationCounts.shared.count("inherited") > 0 else {
            throw RuntimeDependencyError(message: "inherited dependency was not initialized")
        }
        return .result(value: service.message)
    }
}

struct RuntimeDependencyError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct RuntimeRequiredDependencyIntent: AppIntent {
    static var title: LocalizedStringResource = "Required dependency"
    @AppDependency(key: "runtime-required") var service: RuntimeDependencyService
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: service.message) }
}

struct RuntimeFailingDependencyIntent: AppIntent {
    static var title: LocalizedStringResource = "Failing dependency"
    @AppDependency(key: "runtime-failing") var service: RuntimeDependencyService
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: service.message) }
}

struct RuntimeSyncFailingDependencyIntent: AppIntent {
    static var title: LocalizedStringResource = "Synchronous failing dependency"
    @AppDependency(key: "runtime-sync-failing") var service: RuntimeDependencyService
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: service.message) }
}

struct RuntimeSyncDependencyIntent: AppIntent {
    static var title: LocalizedStringResource = "Synchronous dependency"
    @AppDependency(key: "runtime-sync") var service: RuntimeDependencyService
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: service.message) }
}

enum RuntimeCustomDependencyManager {
    static let manager = AppDependencyManager()
}

struct RuntimeCustomDependencyIntent: AppIntent {
    static var title: LocalizedStringResource = "Custom manager dependency"
    @AppDependency(key: "runtime-custom", manager: RuntimeCustomDependencyManager.manager) var service: RuntimeDependencyService
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: service.message) }
}

struct RuntimeDefaultDependencyIntent: AppIntent {
    static var title: LocalizedStringResource = "Default dependency"
    @AppDependency(key: "runtime-default", default: { () async throws -> RuntimeDependencyService in
        RuntimeDependencyService(message: "default dependency")
    }) var service: RuntimeDependencyService
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: service.message) }
}

struct RuntimeSyncDefaultDependencyIntent: AppIntent {
    static var title: LocalizedStringResource = "Synchronous default dependency"
    @AppDependency(key: "runtime-sync-default", default: RuntimeDependencyService(message: "sync default dependency")) var service: RuntimeDependencyService
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: service.message) }
}

struct RuntimeFailingDefaultDependencyIntent: AppIntent {
    static var title: LocalizedStringResource = "Failing default dependency"
    @AppDependency(key: "runtime-failing-default", default: { () async throws -> RuntimeDependencyService in
        throw RuntimeDependencyError(message: "default provider failure")
    }) var service: RuntimeDependencyService
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: service.message) }
}

struct RuntimeChainDependencyIntent: AppIntent {
    static var title: LocalizedStringResource = "Chain dependency"
    @AppDependency(key: "runtime-chain") var service: RuntimeDependencyService
    func perform() async throws -> some IntentResult & ReturnsValue<String> { .result(value: service.message) }
}

struct RuntimeStartsDependencyChainIntent: AppIntent {
    static var title: LocalizedStringResource = "Starts dependency chain"
    func perform() async throws -> IntentResultContainer<Never, RuntimeChainDependencyIntent, Never, Never> {
        .result(opensIntent: RuntimeChainDependencyIntent())
    }
}

struct RuntimeStartsFailingDependencyChainIntent: AppIntent {
    static var title: LocalizedStringResource = "Starts failing dependency chain"
    func perform() async throws -> IntentResultContainer<Never, RuntimeFailingDependencyIntent, Never, Never> {
        .result(opensIntent: RuntimeFailingDependencyIntent())
    }
}

@main
struct ShortcutBridgeRuntimeTests {
    static var passed = 0
    static var failed = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ label: String) {
        if condition() {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL [runtime] \(label)\n", stderr)
        }
    }

    static func execute<I: AppIntent>(_ type: I.Type, parameters: [String: Any] = [:]) async throws -> [String: Any] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LCRuntimeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let requestId = UUID().uuidString
        let request: NSDictionary = [
            "intentIdentifier": String(describing: type),
            "fullyQualifiedTypeName": String(reflecting: type),
            "mangledTypeName": _mangledTypeName(type) ?? "",
            "parameters": parameters
        ]
        let handled = await withCheckedContinuation { continuation in
            ShortcutBridgeDirectRunner.executeRequest(request, responsesDir: directory.path, requestId: requestId) { handled in
                continuation.resume(returning: handled)
            }
        }
        expect(handled, "\(type) resolved by production entry point")
        let response = try Data(contentsOf: directory.appendingPathComponent("\(requestId).json"))
        return try JSONSerialization.jsonObject(with: response) as! [String: Any]
    }

    static func expectText<I: AppIntent>(_ type: I.Type, _ text: String, _ label: String) async throws {
        let response = try await execute(type)
        expect(response["success"] as? Bool == true && response["kind"] as? String == "text" && response["value"] as? String == text, label)
    }

    static func main() async throws {
        try await expectText(RuntimeComputedValueIntent.self, "computed output", "computed public result value is returned")
        try await expectText(RuntimeDialogIntent.self, "dialog output", "standard container dialog is returned")
        try await expectText(RuntimeStoredDialogIntent.self, "stored dialog", "custom stored dialog remains compatible")
        let empty = try await execute(RuntimeEmptyIntent.self)
        expect(empty["success"] as? Bool == true && empty["kind"] as? String == "empty", "void result stays empty")
        let optional = try await execute(RuntimeOptionalValueIntent.self)
        expect(optional["success"] as? Bool == true && optional["kind"] as? String == "empty", "nested optional nil stays empty")
        let dateText = try await execute(RuntimeDateParameterIntent.self, parameters: ["when": "2026-11-30T17:00:00+08:00"])
        expect(dateText["value"] as? String == "2026-11-30T09:00:00Z", "date parameter is parsed from ISO 8601 text with an offset")
        let dateNumber = try await execute(RuntimeDateParameterIntent.self, parameters: ["when": 0])
        expect(dateNumber["value"] as? String == "1970-01-01T00:00:00Z", "date parameter accepts a unix timestamp")
        let badDate = try await execute(RuntimeDateParameterIntent.self, parameters: ["when": "明天"])
        expect(badDate["success"] as? Bool == false, "invalid date parameter is reported as a failure")
        let array = try await execute(RuntimeArrayParameterIntent.self, parameters: ["tags": ["a", "b"]])
        expect(array["value"] as? String == "a|b", "array parameter injects every member")
        let file = try await execute(
            RuntimeFileParameterIntent.self,
            parameters: ["doc": ["base64": "aGVsbG8=", "filename": "hello.txt", "typeIdentifier": "public.plain-text"]]
        )
        expect(file["value"] as? String == "hello.txt:5", "file parameter is rebuilt from a base64 descriptor")
        try await expectText(RuntimeFirstIntent.self, "assigned final", "two-hop chain preserves existing assigned parameter instances")
        try await expectText(RuntimeStoredChainIntent.self, "stored assignment", "custom stored opensIntent remains compatible")
        try await expectText(RuntimeStoredFallbackChainIntent.self, "fallback assignment", "nil stored opensIntent falls through to populated anyOpensIntent")
        if #available(macOS 15.2, iOS 18.2, *) {
            try await expectText(RuntimeErasedChainIntent.self, "erased assignment", "SDK type-erased opensIntent stays supported")
        }
        try await expectText(RuntimeValueAndChainIntent.self, "first value", "an action's value survives its subsequent intent")
        let effectCount = await RuntimeInvocationCounts.shared.count("effect")
        expect(effectCount == 1, "opensIntent executes once even when the first result has a value")
        let loop = try await execute(RuntimeLoopIntent.self)
        expect(loop["success"] as? Bool == false && (loop["error"] as? String)?.contains("后续动作") == true, "cyclic chain fails with explicit depth-limit error")

        AppDependencyManager.shared.add(key: "runtime-required", dependency: { () async throws -> RuntimeDependencyService in
            await RuntimeInvocationCounts.shared.increment("required")
            return RuntimeDependencyService(message: "required dependency")
        })
        try await expectText(RuntimeRequiredDependencyIntent.self, "required dependency", "required async dependency is initialized")

        // Registering an unrelated failing provider must not poison any other action.
        AppDependencyManager.shared.add(key: "runtime-unrelated", dependency: { () async throws -> RuntimeDependencyService in
            throw RuntimeDependencyError(message: "unrelated provider failure")
        })
        try await expectText(RuntimeComputedValueIntent.self, "computed output", "unrelated failing dependency is not initialized")
        try await expectText(RuntimeRequiredDependencyIntent.self, "required dependency", "cached required dependency survives unrelated failure")
        let requiredCount = await RuntimeInvocationCounts.shared.count("required")
        expect(requiredCount == 1, "public dependency setter caches the provider result")

        AppDependencyManager.shared.add(key: "runtime-sync", dependency: RuntimeDependencyService(message: "sync dependency"))
        try await expectText(RuntimeSyncDependencyIntent.self, "sync dependency", "synchronous registered dependency remains available")
        RuntimeCustomDependencyManager.manager.add(key: "runtime-custom", dependency: { () async throws -> RuntimeDependencyService in
            RuntimeDependencyService(message: "custom manager dependency")
        })
        try await expectText(RuntimeCustomDependencyIntent.self, "custom manager dependency", "dependency uses its declared custom manager")
        AppDependencyManager.shared.add(dependency: { () async throws -> RuntimeTypedDependencyService in
            RuntimeTypedDependencyService(message: "type-keyed dependency")
        })
        try await expectText(RuntimeTypedDependencyIntent.self, "type-keyed dependency", "dependency registration without an explicit key is resolved by its type")
        AppDependencyManager.shared.add(key: "runtime-inherited", dependency: { () async throws -> RuntimeDependencyService in
            await RuntimeInvocationCounts.shared.increment("inherited")
            return RuntimeDependencyService(message: "inherited dependency")
        })
        try await expectText(RuntimeInheritedDependencyIntent.self, "inherited dependency", "class intent initializes dependencies inherited from its superclass")

        AppDependencyManager.shared.add(key: "runtime-failing", dependency: { () async throws -> RuntimeDependencyService in
            throw RuntimeDependencyError(message: "required provider failure")
        })
        let failing = try await execute(RuntimeFailingDependencyIntent.self)
        expect(failing["success"] as? Bool == false && failing["error"] as? String == "required provider failure", "required dependency failure propagates")
        let failingChain = try await execute(RuntimeStartsFailingDependencyChainIntent.self)
        expect(failingChain["success"] as? Bool == false && failingChain["error"] as? String == "required provider failure", "chained required dependency failure propagates")

        AppDependencyManager.shared.add(key: "runtime-sync-failing", dependency: { () throws -> RuntimeDependencyService in
            throw RuntimeDependencyError(message: "synchronous required provider failure")
        })
        let syncFailing = try await execute(RuntimeSyncFailingDependencyIntent.self)
        expect(syncFailing["success"] as? Bool == false && syncFailing["error"] as? String == "synchronous required provider failure", "synchronous throwing dependency failure propagates without a fatal getter")

        // The first intent has no dependencies; the second declares its own async provider.
        AppDependencyManager.shared.add(key: "runtime-chain", dependency: { () async throws -> RuntimeDependencyService in
            RuntimeDependencyService(message: "chain dependency")
        })
        try await expectText(RuntimeStartsDependencyChainIntent.self, "chain dependency", "chained intent dependency is initialized")

        try await expectText(RuntimeDefaultDependencyIntent.self, "default dependency", "wrapper-local async default dependency is initialized")
        try await expectText(RuntimeSyncDefaultDependencyIntent.self, "sync default dependency", "wrapper-local synchronous default dependency is initialized")
        let failingDefault = try await execute(RuntimeFailingDefaultDependencyIntent.self)
        expect(failingDefault["success"] as? Bool == false && failingDefault["error"] as? String == "default provider failure", "wrapper-local default dependency failure propagates")

        print("ShortcutBridgeRuntimeTests summary: \(passed) passed, \(failed) failed.")
        if failed > 0 { Foundation.exit(1) }
    }
}
