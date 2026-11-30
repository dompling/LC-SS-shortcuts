import AppIntents
import CoreFoundation
import Foundation
import UniformTypeIdentifiers

private protocol BridgeOptionalType {
    static var nilValue: Self { get }
    static var wrappedType: Any.Type { get }
    static func wrapValue(_ value: Any) -> Self?
}

@available(iOS 16.0, *)
private protocol BridgeResultContainer {
    var bridgeDialog: IntentDialog? { get }
    var bridgeOpensIntent: (any AppIntent)? { get }
}

@available(iOS 16.0, *)
extension IntentResultContainer: BridgeResultContainer {
    fileprivate var bridgeDialog: IntentDialog? { dialog }

    fileprivate var bridgeOpensIntent: (any AppIntent)? {
        if let intent = opensIntent { return intent }
        // iOS 18.2's type-erased factory stores the intent outside the public generic slot.
        return Mirror(reflecting: self).children.first { $0.label == "anyOpensIntent" }
            .flatMap { ShortcutBridgeValueSerializer.unwrapOptional($0.value) } as? any AppIntent
    }
}

@available(iOS 16.0, *)
private protocol BridgeAppDependency {
    func resolveForBridge() async throws
}

@available(iOS 16.0, *)
extension AppDependency: BridgeAppDependency {
    fileprivate func resolveForBridge() async throws {
        let mirror = Mirror(reflecting: self)
        guard let key = mirror.children.first(where: { $0.label == "key" })?.value as? AnyHashable,
              let manager = mirror.children.first(where: { $0.label == "manager" })?.value as? AppDependencyManager else {
            throw Self.bridgeError("当前系统不支持读取此动作的依赖配置。")
        }

        // AppDependency has no public async resolver. Inspect only this wrapper's registration,
        // then use the public setter; never mutate the manager's private cache or lock storage.
        var providers: [Int: Any]?
        for first in Mirror(reflecting: manager).children {
            for second in Mirror(reflecting: first.value).children {
                for third in Mirror(reflecting: second.value).children {
                    if let entries = third.value as? [Int: Any] { providers = entries }
                }
            }
        }
        guard let providers else {
            throw Self.bridgeError("当前系统不支持初始化此动作的依赖。")
        }
        if let entry = providers[key.hashValue] {
            guard let providerField = Mirror(reflecting: entry).children.first(where: { $0.label == "provider" }) else {
                throw Self.bridgeError("当前系统的动作依赖格式不受支持。")
            }
            guard let rawProvider = ShortcutBridgeValueSerializer.unwrapOptional(providerField.value) else {
                return // A synchronous registration or a value already cached by the public setter.
            }
            guard let provider = rawProvider as? (@Sendable () async throws -> Any) else {
                throw Self.bridgeError("无法读取此动作的异步依赖提供器。")
            }
            guard let resolved = try await provider() as? Value else {
                throw Self.bridgeError("动作依赖的返回类型不匹配：\(Value.self)。")
            }
            wrappedValue = resolved
        } else if let rawDefault = mirror.children.first(where: { $0.label == "defaultValueProvider" })
            .flatMap({ ShortcutBridgeValueSerializer.unwrapOptional($0.value) }),
                  let defaultProvider = rawDefault as? (() async throws -> Value) {
            wrappedValue = try await defaultProvider()
        } else {
            throw Self.bridgeError("动作所需的依赖尚未注册：\(key)。")
        }
    }

    private static func bridgeError(_ message: String) -> NSError {
        NSError(domain: "ShortcutBridge", code: 4, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

extension Optional: BridgeOptionalType {
    static var nilValue: Optional<Wrapped> { nil }
    static var wrappedType: Any.Type { Wrapped.self }
    static func wrapValue(_ value: Any) -> Optional<Wrapped>? {
        guard let typed = value as? Wrapped else { return nil }
        return .some(typed)
    }
}

private protocol BridgeArrayType {
    static var bridgeElementType: Any.Type { get }
    static func bridgeMakeArray(_ elements: [Any]) -> Any?
}

extension Array: BridgeArrayType {
    static var bridgeElementType: Any.Type { Element.self }
    static func bridgeMakeArray(_ elements: [Any]) -> Any? { elements as? [Element] }
}

@available(iOS 16.0, *)
extension AppEntity {
    static func bridgeDefaultQuery() -> any EntityQuery { defaultQuery }
}

@available(iOS 16.0, *)
private func instantiateAppEnum<E: AppEnum>(_ enumType: E.Type, from rawString: String) -> E? {
    if let raw = E.RawValue(rawString), let exact = E(rawValue: raw) {
        return exact
    }
    for candidate in E.allCases {
        if String(describing: candidate.rawValue).caseInsensitiveCompare(rawString) == .orderedSame ||
           String(describing: candidate).caseInsensitiveCompare(rawString) == .orderedSame {
            return candidate
        }
    }
    return nil
}

@available(iOS 16.0, *)
@objc(LCShortcutBridgeDirectRunner)
public final class ShortcutBridgeDirectRunner: NSObject {

    /// Execute the target AppIntent directly in-process via Swift runtime metadata, bypassing system linkd XPC lookup.
    @objc(executeRequest:responsesDir:requestId:completion:)
    public static func executeRequest(
        _ request: NSDictionary,
        responsesDir: String,
        requestId: String,
        completion: @escaping @Sendable (Bool) -> Void
    ) {
        let intentId = (request["intentIdentifier"] as? String) ?? ""
        let actionName = (request["actionName"] as? String) ?? intentId
        let mangled = (request["mangledTypeName"] as? String) ?? ""
        let fqName = (request["fullyQualifiedTypeName"] as? String) ?? ""
        let hasDeclaredOutput = (request["hasDeclaredOutput"] as? Bool) ?? false
        let rawParams = (request["parameters"] as? [String: Any]) ?? [:]

        ShortcutBridgeGuestLogger.log(
            "DirectRunner",
            "收到请求 id=\(requestId) action=\(actionName)(\(intentId)) mangled=\(mangled) fqName=\(fqName) hasDeclaredOutput=\(hasDeclaredOutput) params=\(redactedParameters(rawParams))"
        )

        guard let intentType = resolveIntentType(
            mangledTypeName: mangled,
            fullyQualifiedTypeName: fqName,
            intentIdentifier: intentId
        ) else {
            ShortcutBridgeGuestLogger.log("DirectRunner", "未能解析 Swift AppIntent 类型，回退至 LNAppContext")
            completion(false)
            return
        }

        let resolvedTypeName = String(reflecting: intentType)
        ShortcutBridgeGuestLogger.log("DirectRunner", "成功解析类型: \(resolvedTypeName)")

        Task { @MainActor in
            let startTime = Date()
            do {
                let (finalResult, injectedSummary) = try await instantiateAndPerform(
                    intentType,
                    parameters: rawParams
                )
                let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
                let resultSummary = writeSuccessEnvelope(
                    from: finalResult,
                    responsesDir: responsesDir,
                    requestId: requestId
                )
                ShortcutBridgeGuestLogger.log(
                    "DirectRunner",
                    "执行成功 id=\(requestId) 耗时=\(elapsedMs)ms injected=\(injectedSummary) returnContainer=\(type(of: finalResult)) output=\(resultSummary)"
                )
                ShortcutBridgeGuestLogger.writeSnapshot([
                    "requestId": requestId,
                    "appBundleId": Bundle.main.bundleIdentifier ?? "",
                    "actionName": actionName,
                    "intentIdentifier": intentId,
                    "resolvedSwiftType": resolvedTypeName,
                    "hasDeclaredOutputInMetadata": hasDeclaredOutput,
                    "injectedParameters": injectedSummary,
                    "returnSwiftType": "\(type(of: finalResult))",
                    "outputSummary": resultSummary,
                    "elapsedMs": elapsedMs,
                    "status": "success"
                ])
            } catch {
                let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
                ShortcutBridgeGuestLogger.log(
                    "DirectRunner",
                    "执行报错 id=\(requestId) 耗时=\(elapsedMs)ms error=\(error.localizedDescription)"
                )
                ShortcutBridgeGuestLogger.writeSnapshot([
                    "requestId": requestId,
                    "appBundleId": Bundle.main.bundleIdentifier ?? "",
                    "actionName": actionName,
                    "intentIdentifier": intentId,
                    "resolvedSwiftType": resolvedTypeName,
                    "hasDeclaredOutputInMetadata": hasDeclaredOutput,
                    "error": error.localizedDescription,
                    "elapsedMs": elapsedMs,
                    "status": "error"
                ])
                writeFailureEnvelope(error.localizedDescription, responsesDir: responsesDir, requestId: requestId)
            }
            completion(true)
        }
    }

    // MARK: - Type Resolution

    private static func resolveIntentType(
        mangledTypeName: String,
        fullyQualifiedTypeName: String,
        intentIdentifier: String
    ) -> (any AppIntent.Type)? {
        if let direct = lookupIntentTypeOnce(
            mangledTypeName: mangledTypeName,
            fullyQualifiedTypeName: fullyQualifiedTypeName,
            intentIdentifier: intentIdentifier
        ) {
            return direct
        }
        loadCandidateFrameworks(fullyQualifiedTypeName: fullyQualifiedTypeName)
        return lookupIntentTypeOnce(
            mangledTypeName: mangledTypeName,
            fullyQualifiedTypeName: fullyQualifiedTypeName,
            intentIdentifier: intentIdentifier
        )
    }

    private static func lookupIntentTypeOnce(
        mangledTypeName: String,
        fullyQualifiedTypeName: String,
        intentIdentifier: String
    ) -> (any AppIntent.Type)? {
        var candidates: [String] = []
        let trimmed = mangledTypeName.replacingOccurrences(of: "^_?\\$s", with: "", options: .regularExpression)
        if !trimmed.isEmpty { candidates.append(trimmed) }

        let parts = fullyQualifiedTypeName.split(separator: ".").map(String.init)
        if parts.count == 2 {
            let mod = parts[0], typ = parts[1]
            candidates.append("\(mod.utf8.count)\(mod)\(typ.utf8.count)\(typ)V")
            candidates.append("\(mod.utf8.count)\(mod)\(typ.utf8.count)\(typ)C")
        }

        for candidate in candidates {
            let resolved: Any.Type? = Array(candidate.utf8).withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return nil }
                return _getTypeByMangledNameInContext(base, UInt(buf.count), genericContext: nil, genericArguments: nil)
            }
            if let intentType = resolved as? any AppIntent.Type {
                return intentType
            }
        }

        for className in [fullyQualifiedTypeName, intentIdentifier] where !className.isEmpty {
            if let cls = NSClassFromString(className) as? any AppIntent.Type {
                return cls
            }
        }
        return nil
    }

    private static func loadCandidateFrameworks(fullyQualifiedTypeName: String) {
        let fm = FileManager.default
        let frameworksURL = Bundle.main.bundleURL.appendingPathComponent("Frameworks", isDirectory: true)
        if let moduleName = fullyQualifiedTypeName.split(separator: ".").first.map(String.init), !moduleName.isEmpty {
            let exactFW = frameworksURL.appendingPathComponent("\(moduleName).framework", isDirectory: true)
            if fm.fileExists(atPath: exactFW.path) {
                Bundle(url: exactFW)?.load()
            }
        }
        guard let children = try? fm.contentsOfDirectory(at: frameworksURL, includingPropertiesForKeys: nil) else { return }
        for url in children where url.pathExtension == "framework" {
            if fm.fileExists(atPath: url.appendingPathComponent("Metadata.appintents").path) {
                Bundle(url: url)?.load()
            }
        }
    }

    // MARK: - Parameter Injection & Execution

    @MainActor
    private static func instantiateAndPerform(
        _ intentType: any AppIntent.Type,
        parameters: [String: Any]
    ) async throws -> (any IntentResult, [String: String]) {
        let intent = intentType.init()
        var injectedSummary: [String: String] = [:]
        for child in Mirror(reflecting: intent).children {
            guard let rawLabel = child.label,
                  let paramBox = child.value as? any AnyIntentValue else {
                continue
            }
            let key = rawLabel.hasPrefix("_") ? String(rawLabel.dropFirst()) : rawLabel
            let status = try await populateParameter(paramBox, key: key, rawValue: parameters[key])
            injectedSummary[key] = status
        }
        return (try await performIntent(intent, depth: 0), injectedSummary)
    }

    @MainActor
    private static func performIntent(_ intent: any AppIntent, depth: Int) async throws -> any IntentResult {
        var dependencyMirror: Mirror? = Mirror(reflecting: intent)
        while let mirror = dependencyMirror {
            for child in mirror.children {
                if let dependency = child.value as? any BridgeAppDependency {
                    try await dependency.resolveForBridge()
                }
            }
            dependencyMirror = mirror.superclassMirror
        }
        let result = try await intent.perform()
        let nextIntent: (any AppIntent)?
        if let container = result as? any BridgeResultContainer {
            nextIntent = container.bridgeOpensIntent
        } else {
            // Preserve support for custom results with stored fields. The marker protocols
            // do not expose public getters for arbitrary computed dialog/opensIntent values.
            nextIntent = ["opensIntent", "anyOpensIntent"].lazy.compactMap { label in
                Mirror(reflecting: result).children.first { $0.label == label }
                    .flatMap { ShortcutBridgeValueSerializer.unwrapOptional($0.value) } as? any AppIntent
            }.first
        }
        if let nextIntent {
            guard depth < 3 else {
                throw NSError(domain: "ShortcutBridge", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "后续动作超过执行上限，可能存在循环调用。"])
            }
            ShortcutBridgeGuestLogger.log("DirectRunner", "触发后续动作: \(type(of: nextIntent))")
            let chainedResult = try await performIntent(nextIntent, depth: depth + 1)
            if ShortcutBridgeValueSerializer.unwrapOptional(result.value as Any) != nil { return result }
            return chainedResult
        }
        return result
    }

    private static func populateParameter<P: AnyIntentValue>(
        _ box: P,
        key: String,
        rawValue: Any?
    ) async throws -> String {
        guard let param = box as? IntentParameter<P.Value> else { return "skipped" }
        if let rawValue, !(rawValue is NSNull) {
            // Reason: casting an `Any?` straight to an optional target type turns a
            // failed conversion (nil) into a successful nil assignment, hiding the error.
            let convertedValue = await convertValue(rawValue, to: P.Value.self)
            guard let convertedValue, let converted = convertedValue as? P.Value else {
                throw NSError(
                    domain: "ShortcutBridge",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "参数「\(key)」无法转换为目标类型 \(P.Value.self)。"]
                )
            }
            param.wrappedValue = converted
            return "set(\(converted))"
        }

        if let defaultVal = param.defaultValue {
            if let direct = defaultVal as? P.Value {
                param.wrappedValue = direct
                return "default(\(direct))"
            }
            if let optType = P.Value.self as? any BridgeOptionalType.Type,
               let wrapped = optType.wrapValue(defaultVal) as? P.Value {
                param.wrappedValue = wrapped
                return "defaultOptional(\(defaultVal))"
            }
        }

        if let optType = P.Value.self as? any BridgeOptionalType.Type,
           let nilVal = optType.nilValue as? P.Value {
            param.wrappedValue = nilVal
            return "nil"
        }
        return "untouched"
    }

    private static func exactInteger<T: FixedWidthInteger>(_ raw: Any, _ type: T.Type) -> T? {
        if let number = raw as? NSNumber {
            let value = number.doubleValue
            guard value.isFinite, value == value.rounded(),
                  value >= Double(T.min), value <= Double(T.max) else { return nil }
            return T(exactly: Int64(value))
        }
        return (raw as? String).flatMap(T.init)
    }

    private static func convertValue(_ raw: Any, to targetType: Any.Type) async -> Any? {
        if let optType = targetType as? any BridgeOptionalType.Type {
            guard let inner = await convertValue(raw, to: optType.wrappedType) else { return nil }
            return optType.wrapValue(inner)
        }
        if targetType == String.self { return (raw as? String) ?? "\(raw)" }
        if targetType == Bool.self {
            if let b = raw as? Bool { return b }
            if let n = raw as? NSNumber { return n.boolValue }
            if let s = raw as? String { return ["true", "1", "yes", "是", "开"].contains(s.lowercased()) }
            return nil
        }
        if targetType == Int.self { return (raw as? NSNumber)?.intValue ?? (raw as? String).flatMap(Int.init) }
        if targetType == Int64.self { return (raw as? NSNumber)?.int64Value ?? (raw as? String).flatMap(Int64.init) }
        // Reason: NSNumber.int8Value/int16Value/int32Value truncate out-of-range input,
        // silently corrupting the value the guest receives. Reject it instead.
        if targetType == Int32.self { return exactInteger(raw, Int32.self) }
        if targetType == Int16.self { return exactInteger(raw, Int16.self) }
        if targetType == Int8.self { return exactInteger(raw, Int8.self) }
        if targetType == Double.self { return (raw as? NSNumber)?.doubleValue ?? (raw as? String).flatMap(Double.init) }
        if targetType == Decimal.self { return (raw as? NSNumber)?.decimalValue ?? (raw as? String).flatMap { Decimal(string: $0) } }
        if targetType == URL.self { return (raw as? URL) ?? (raw as? String).flatMap(URL.init(string:)) }
        if targetType == Date.self {
            if let date = raw as? Date { return date }
            if let number = raw as? NSNumber {
                return Date(timeIntervalSince1970: normalizedUNIXSeconds(number.doubleValue))
            }
            if let text = raw as? String {
                return parseBridgeDate(text)
            }
            return nil
        }
        if targetType == IntentFile.self {
            return makeBridgeIntentFile(from: raw)
        }
        if targetType == AttributedString.self { return AttributedString((raw as? String) ?? "\(raw)") }
        if #available(iOS 17.2, *), targetType == StringSearchCriteria.self {
            return StringSearchCriteria(term: (raw as? String) ?? "\(raw)")
        }
        if let arrayType = targetType as? any BridgeArrayType.Type {
            guard let list = raw as? [Any] else { return nil }
            var converted: [Any] = []
            converted.reserveCapacity(list.count)
            for item in list {
                guard let value = await convertValue(item, to: arrayType.bridgeElementType) else { return nil }
                converted.append(value)
            }
            return arrayType.bridgeMakeArray(converted)
        }
        if let entityType = targetType as? any AppEntity.Type {
            let identifier: String
            if let text = raw as? String {
                identifier = text
            } else if let number = raw as? NSNumber {
                identifier = number.stringValue
            } else {
                return nil
            }
            return await resolveBridgeEntity(entityType, identifier: identifier)
        }
        if let enumType = targetType as? any AppEnum.Type {
            return instantiateAppEnum(enumType, from: (raw as? String) ?? "\(raw)")
        }
        return raw
    }

    private static func parseBridgeDate(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Reason: ISO8601DateFormatter cannot parse every RFC 3339 combination
        // (fractional seconds + numeric offset fails in both option sets).
        if let date = try? Date(trimmed, strategy: .iso8601) { return date }
        if let seconds = Double(trimmed) {
            return Date(timeIntervalSince1970: normalizedUNIXSeconds(seconds))
        }
        return nil
    }

    private static func normalizedUNIXSeconds(_ value: Double) -> Double {
        abs(value) >= 100_000_000_000 ? value / 1000 : value
    }

    private static func makeBridgeIntentFile(from raw: Any) -> IntentFile? {
        guard let dictionary = raw as? [String: Any],
              let encoded = dictionary["base64"] as? String else { return nil }
        let compact = encoded.filter { !$0.isWhitespace }
        guard !compact.isEmpty, let data = Data(base64Encoded: compact), data.count <= 32 * 1024 * 1024 else { return nil }
        let filename = (dictionary["filename"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "input.bin"
        let typeString = (dictionary["typeIdentifier"] as? String) ?? "public.data"
        let type = UTType(typeString) ?? .data
        return IntentFile(data: data, filename: filename, type: type)
    }

    private static func resolveBridgeEntity(_ entityType: any AppEntity.Type, identifier: String) async -> Any? {
        await resolveBridgeEntityQuery(entityType.bridgeDefaultQuery(), identifier: identifier)
    }

    private static func resolveBridgeEntityQuery<Q: EntityQuery>(_ query: Q, identifier: String) async -> Any? {
        if let stringQuery = query as? any EntityStringQuery {
            if let value = await queryBridgeStringEntities(stringQuery, identifier: identifier) {
                return value
            }
        }
        guard let id = Q.Entity.ID.entityIdentifier(for: identifier) else { return nil }
        guard let entities = try? await query.entities(for: [id]), entities.count == 1 else { return nil }
        return entities.first
    }

    private static func queryBridgeStringEntities<Q: EntityStringQuery>(
        _ query: Q,
        identifier: String
    ) async -> Any? {
        guard let values = try? await query.entities(matching: identifier),
              let list = values as? [Any],
              list.count == 1 else { return nil }
        return list.first
    }

    // MARK: - Verbatim Output Serialization

    private static func writeSuccessEnvelope(from result: any IntentResult, responsesDir: String, requestId: String) -> String {
        let rawValue = ShortcutBridgeValueSerializer.unwrapOptional(result.value as Any)
        let rawDialog = (result as? any BridgeResultContainer)?.bridgeDialog
            ?? Mirror(reflecting: result).children.first { $0.label == "dialog" }
                .flatMap { ShortcutBridgeValueSerializer.unwrapOptional($0.value) } as? IntentDialog

        if let file = rawValue as? IntentFile {
            guard writeBinary(file.data, responsesDir: responsesDir, requestId: requestId) else {
                writeFailureEnvelope("应用返回的文件写入失败。", responsesDir: responsesDir, requestId: requestId)
                return "file(write-failed)"
            }
            let uti = file.type?.identifier ?? "public.data"
            writeEnvelope(["success": true, "kind": "file", "filename": file.filename, "typeIdentifier": uti], responsesDir: responsesDir, requestId: requestId)
            return "file(\(file.filename), \(uti), \(file.data.count) bytes)"
        }

        if let bytes = rawValue as? Data {
            guard writeBinary(bytes, responsesDir: responsesDir, requestId: requestId) else {
                writeFailureEnvelope("应用返回的数据写入失败。", responsesDir: responsesDir, requestId: requestId)
                return "data(write-failed)"
            }
            writeEnvelope(["success": true, "kind": "file", "filename": "output.bin", "typeIdentifier": "public.data"], responsesDir: responsesDir, requestId: requestId)
            return "data(\(bytes.count) bytes)"
        }

        if let url = rawValue as? URL {
            if url.isFileURL, let bytes = try? Data(contentsOf: url) {
                guard writeBinary(bytes, responsesDir: responsesDir, requestId: requestId) else {
                    writeFailureEnvelope("应用返回的文件写入失败。", responsesDir: responsesDir, requestId: requestId)
                    return "fileURL(write-failed)"
                }
                let uti = UTType(filenameExtension: url.pathExtension)?.identifier ?? "public.data"
                writeEnvelope(["success": true, "kind": "file", "filename": url.lastPathComponent, "typeIdentifier": uti], responsesDir: responsesDir, requestId: requestId)
                return "fileURL(\(url.lastPathComponent), \(bytes.count) bytes)"
            }
            writeEnvelope(["success": true, "kind": "text", "value": url.absoluteString], responsesDir: responsesDir, requestId: requestId)
            return "url(\(url.scheme ?? "unknown"))"
        }

        if let rawValue {
            let jsonCandidate = ShortcutBridgeValueSerializer.serializeToJSONObject(rawValue, depth: 0)
            if let str = jsonCandidate as? String {
                writeEnvelope(["success": true, "kind": "text", "value": str], responsesDir: responsesDir, requestId: requestId)
                return "text(\(str.count) chars)"
            }
            if let num = jsonCandidate as? NSNumber {
                let isBool = CFGetTypeID(num) == CFBooleanGetTypeID()
                let text = isBool ? (num.boolValue ? "true" : "false") : num.stringValue
                writeEnvelope(["success": true, "kind": "text", "value": text], responsesDir: responsesDir, requestId: requestId)
                return "scalar(isBool=\(isBool))"
            }
            if JSONSerialization.isValidJSONObject(jsonCandidate) {
                writeEnvelope(["success": true, "kind": "json", "value": jsonCandidate], responsesDir: responsesDir, requestId: requestId)
                return "json(\(type(of: rawValue)))"
            }
            let fallbackText = "\(rawValue)"
            writeEnvelope(["success": true, "kind": "text", "value": fallbackText], responsesDir: responsesDir, requestId: requestId)
            return "textFallback(\(fallbackText.count) chars)"
        }

        if let rawDialog, let dialogText = ShortcutBridgeValueSerializer.extractDialogString(rawDialog), !dialogText.isEmpty {
            writeEnvelope(["success": true, "kind": "text", "value": dialogText], responsesDir: responsesDir, requestId: requestId)
            return "dialog(\(dialogText.count) chars)"
        }

        writeEnvelope(["success": true, "kind": "empty"], responsesDir: responsesDir, requestId: requestId)
        return "void(动作本身未返回任何值或对话)"
    }

    private static func writeBinary(_ data: Data, responsesDir: String, requestId: String) -> Bool {
        guard data.count <= 32 * 1024 * 1024 else { return false }
        let binURL = URL(fileURLWithPath: responsesDir).appendingPathComponent("\(requestId).bin")
        do {
            try FileManager.default.createDirectory(atPath: responsesDir, withIntermediateDirectories: true)
            try data.write(to: binURL, options: [.atomic])
            return true
        } catch {
            return false
        }
    }

    private static func redactedParameters(_ values: [String: Any]) -> String {
        values.keys.sorted().map { key in
            let shape: String
            if let value = values[key] {
                switch value {
                case let text as String: shape = "string(\(text.count))"
                case is NSNumber: shape = "number"
                case let list as [Any]: shape = "array(\(list.count))"
                case let dict as [String: Any]: shape = "dictionary(\(dict.count))"
                default: shape = String(describing: type(of: value))
                }
            } else {
                shape = "nil"
            }
            return "\(key)=\(shape)"
        }.joined(separator: ",")
    }

    private static func writeFailureEnvelope(_ message: String, responsesDir: String, requestId: String) {
        writeEnvelope(["success": false, "error": message.isEmpty ? "执行失败" : message], responsesDir: responsesDir, requestId: requestId)
    }

    private static func writeEnvelope(_ dict: [String: Any], responsesDir: String, requestId: String) {
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        try? FileManager.default.createDirectory(atPath: responsesDir, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: []) else { return }
        let outURL = URL(fileURLWithPath: responsesDir).appendingPathComponent("\(requestId).json")
        try? data.write(to: outURL, options: [.atomic])
    }
}
