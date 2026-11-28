import AppIntents
import CoreFoundation
import Foundation
import UniformTypeIdentifiers
import os

private protocol BridgeOptionalType {
    static var nilValue: Self { get }
    static var wrappedType: Any.Type { get }
    static func wrapValue(_ value: Any) -> Self?
}

extension Optional: BridgeOptionalType {
    static var nilValue: Optional<Wrapped> { nil }
    static var wrappedType: Any.Type { Wrapped.self }
    static func wrapValue(_ value: Any) -> Optional<Wrapped>? {
        guard let typed = value as? Wrapped else { return nil }
        return .some(typed)
    }
}

@available(iOS 16.0, *)
private func instantiateAppEnum<E: AppEnum>(_ enumType: E.Type, from rawString: String) -> E? {
    if let raw = E.RawValue(rawString), let exact = E(rawValue: raw) {
        return exact
    }
    for candidate in E.allCases {
        if String(describing: candidate.rawValue).caseInsensitiveCompare(rawString) == .orderedSame {
            return candidate
        }
    }
    return nil
}

private func unwrapOptional(_ value: Any) -> Any? {
    let mirror = Mirror(reflecting: value)
    guard mirror.displayStyle == .optional else {
        return value
    }
    guard let first = mirror.children.first else {
        return nil
    }
    return unwrapOptional(first.value)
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
        let mangled = (request["mangledTypeName"] as? String) ?? ""
        let fqName = (request["fullyQualifiedTypeName"] as? String) ?? ""
        let rawParams = (request["parameters"] as? [String: Any]) ?? [:]

        guard let intentType = resolveIntentType(
            mangledTypeName: mangled,
            fullyQualifiedTypeName: fqName,
            intentIdentifier: intentId
        ) else {
            completion(false)
            return
        }

        Task { @MainActor in
            do {
                try await warmAppDependencies()
                let finalResult = try await instantiateAndPerform(intentType, parameters: rawParams, depth: 0)
                writeSuccessEnvelope(from: finalResult, responsesDir: responsesDir, requestId: requestId)
            } catch {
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

        // Reason: Modular guest apps (e.g. Bilibili) may place AppIntents in lazy-loaded embedded Frameworks/*.framework.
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
        let trimmed = mangledTypeName
            .replacingOccurrences(of: "^_?\\$s", with: "", options: .regularExpression)
        if !trimmed.isEmpty {
            candidates.append(trimmed)
        }

        let parts = fullyQualifiedTypeName.split(separator: ".").map(String.init)
        if parts.count == 2 {
            let mod = parts[0]
            let typ = parts[1]
            candidates.append("\(mod.utf8.count)\(mod)\(typ.utf8.count)\(typ)V")
            candidates.append("\(mod.utf8.count)\(mod)\(typ.utf8.count)\(typ)C")
        }

        for candidate in candidates {
            let resolved: Any.Type? = Array(candidate.utf8).withUnsafeBufferPointer { buf in
                guard let base = buf.baseAddress else { return nil }
                return _getTypeByMangledNameInContext(
                    base,
                    UInt(buf.count),
                    genericContext: nil,
                    genericArguments: nil
                )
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
        guard let children = try? fm.contentsOfDirectory(at: frameworksURL, includingPropertiesForKeys: nil) else {
            return
        }
        for url in children where url.pathExtension == "framework" {
            let metaPath = url.appendingPathComponent("Metadata.appintents").path
            if fm.fileExists(atPath: metaPath) {
                Bundle(url: url)?.load()
            }
        }
    }

    // MARK: - @Dependency Initialization

    private static func warmAppDependencies() async throws {
        if let delegate = (AppDependencyManager.self as AnyObject)
            .value(forKey: "delegate") as AnyObject?,
           delegate.responds(to: NSSelectorFromString("prepareDependencies")) {
            _ = delegate
        }
        for c1 in Mirror(reflecting: AppDependencyManager.shared).children {
            for c2 in Mirror(reflecting: c1.value).children {
                for c3 in Mirror(reflecting: c2.value).children {
                    guard let dict = c3.value as? [Int: Any] else { continue }
                    for (_, dpVal) in dict {
                        let dpMirror = Mirror(reflecting: dpVal)
                        let rawProv = dpMirror.children.first { $0.label == "provider" }
                            .flatMap { unwrapOptional($0.value) }
                        guard let prov = rawProv as? (@Sendable () async throws -> Any),
                              let lockVal = dpMirror.children.first(where: { $0.label == "cachedValue" })?.value,
                              let buf = Mirror(reflecting: lockVal).children.first?.value as? ManagedBuffer<Any?, os_unfair_lock_s> else {
                            continue
                        }
                        let alreadyCached = buf.withUnsafeMutablePointers { headerPtr, lockPtr -> Bool in
                            os_unfair_lock_lock(lockPtr)
                            defer { os_unfair_lock_unlock(lockPtr) }
                            return headerPtr.pointee != nil
                        }
                        if !alreadyCached {
                            let resolved = try await prov()
                            buf.withUnsafeMutablePointers { headerPtr, lockPtr in
                                os_unfair_lock_lock(lockPtr)
                                if headerPtr.pointee == nil {
                                    headerPtr.pointee = resolved
                                }
                                os_unfair_lock_unlock(lockPtr)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Parameter Injection & Execution

    @MainActor
    private static func instantiateAndPerform(
        _ intentType: any AppIntent.Type,
        parameters: [String: Any],
        depth: Int
    ) async throws -> Any {
        let intent = intentType.init()
        for child in Mirror(reflecting: intent).children {
            guard let rawLabel = child.label,
                  let paramBox = child.value as? any AnyIntentValue else {
                continue
            }
            let key = rawLabel.hasPrefix("_") ? String(rawLabel.dropFirst()) : rawLabel
            try populateParameter(paramBox, key: key, rawValue: parameters[key])
        }
        let result = try await intent.perform()

        if depth < 3 {
            let resMirror = Mirror(reflecting: result)
            let hasValue = resMirror.children.first { $0.label == "value" }
                .flatMap { unwrapOptional($0.value) } != nil
            if !hasValue {
                for label in ["opensIntent", "anyOpensIntent"] {
                    if let nextRaw = resMirror.children.first(where: { $0.label == label })
                        .flatMap({ unwrapOptional($0.value) }),
                       let nextIntent = nextRaw as? any AppIntent {
                        return try await performChainedIntent(nextIntent, depth: depth + 1)
                    }
                }
            }
        }
        return result
    }

    @MainActor
    private static func performChainedIntent(_ intent: any AppIntent, depth: Int) async throws -> Any {
        try await intent.perform()
    }

    private static func populateParameter<P: AnyIntentValue>(
        _ box: P,
        key: String,
        rawValue: Any?
    ) throws {
        guard let param = box as? IntentParameter<P.Value> else { return }
        if let rawValue, !(rawValue is NSNull) {
            guard let converted = convertValue(rawValue, to: P.Value.self) as? P.Value else {
                throw NSError(
                    domain: "ShortcutBridge",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "参数「\(key)」无法转换为目标类型 \(P.Value.self)。"]
                )
            }
            param.wrappedValue = converted
            return
        }

        if let defaultVal = param.defaultValue {
            if let direct = defaultVal as? P.Value {
                param.wrappedValue = direct
                return
            }
            if let optType = P.Value.self as? any BridgeOptionalType.Type,
               let wrapped = optType.wrapValue(defaultVal) as? P.Value {
                param.wrappedValue = wrapped
                return
            }
        }

        if let optType = P.Value.self as? any BridgeOptionalType.Type,
           let nilVal = optType.nilValue as? P.Value {
            param.wrappedValue = nilVal
        }
    }

    private static func convertValue(_ raw: Any, to targetType: Any.Type) -> Any? {
        if let optType = targetType as? any BridgeOptionalType.Type {
            guard let inner = convertValue(raw, to: optType.wrappedType) else { return nil }
            return optType.wrapValue(inner)
        }
        if targetType == String.self {
            return (raw as? String) ?? "\(raw)"
        }
        if targetType == Bool.self {
            if let b = raw as? Bool { return b }
            if let n = raw as? NSNumber { return n.boolValue }
            if let s = raw as? String {
                return ["true", "1", "yes", "是", "开"].contains(s.lowercased())
            }
            return nil
        }
        if targetType == Int.self { return (raw as? NSNumber)?.intValue ?? (raw as? String).flatMap(Int.init) }
        if targetType == Int64.self { return (raw as? NSNumber)?.int64Value ?? (raw as? String).flatMap(Int64.init) }
        if targetType == Int32.self { return (raw as? NSNumber)?.int32Value ?? (raw as? String).flatMap(Int32.init) }
        if targetType == Int16.self { return (raw as? NSNumber)?.int16Value ?? (raw as? String).flatMap(Int16.init) }
        if targetType == Int8.self { return (raw as? NSNumber)?.int8Value ?? (raw as? String).flatMap(Int8.init) }
        if targetType == Double.self { return (raw as? NSNumber)?.doubleValue ?? (raw as? String).flatMap(Double.init) }
        if targetType == Decimal.self { return (raw as? NSNumber)?.decimalValue ?? (raw as? String).flatMap { Decimal(string: $0) } }
        if targetType == URL.self { return (raw as? URL) ?? (raw as? String).flatMap(URL.init(string:)) }
        if targetType == AttributedString.self { return AttributedString((raw as? String) ?? "\(raw)") }
        if #available(iOS 17.2, *), targetType == StringSearchCriteria.self {
            return StringSearchCriteria(term: (raw as? String) ?? "\(raw)")
        }
        if let enumType = targetType as? any AppEnum.Type {
            return instantiateAppEnum(enumType, from: (raw as? String) ?? "\(raw)")
        }
        return raw
    }

    // MARK: - Verbatim Output Serialization

    private static func writeSuccessEnvelope(from result: Any, responsesDir: String, requestId: String) {
        let resMirror = Mirror(reflecting: result)
        let rawValue = resMirror.children.first { $0.label == "value" }.flatMap { unwrapOptional($0.value) }
        let rawDialog = resMirror.children.first { $0.label == "dialog" }.flatMap { unwrapOptional($0.value) }

        if let file = rawValue as? IntentFile {
            let binURL = URL(fileURLWithPath: responsesDir).appendingPathComponent("\(requestId).bin")
            try? FileManager.default.createDirectory(atPath: responsesDir, withIntermediateDirectories: true)
            try? file.data.write(to: binURL, options: [.atomic])
            writeEnvelope([
                "success": true,
                "kind": "file",
                "filename": file.filename,
                "typeIdentifier": file.type?.identifier ?? "public.data"
            ], responsesDir: responsesDir, requestId: requestId)
            return
        }

        if let bytes = rawValue as? Data {
            let binURL = URL(fileURLWithPath: responsesDir).appendingPathComponent("\(requestId).bin")
            try? FileManager.default.createDirectory(atPath: responsesDir, withIntermediateDirectories: true)
            try? bytes.write(to: binURL, options: [.atomic])
            writeEnvelope([
                "success": true,
                "kind": "file",
                "filename": "output.bin",
                "typeIdentifier": "public.data"
            ], responsesDir: responsesDir, requestId: requestId)
            return
        }

        if let url = rawValue as? URL {
            if url.isFileURL, let bytes = try? Data(contentsOf: url) {
                let binURL = URL(fileURLWithPath: responsesDir).appendingPathComponent("\(requestId).bin")
                try? FileManager.default.createDirectory(atPath: responsesDir, withIntermediateDirectories: true)
                try? bytes.write(to: binURL, options: [.atomic])
                let uti = UTType(filenameExtension: url.pathExtension)?.identifier ?? "public.data"
                writeEnvelope([
                    "success": true,
                    "kind": "file",
                    "filename": url.lastPathComponent,
                    "typeIdentifier": uti
                ], responsesDir: responsesDir, requestId: requestId)
                return
            }
            writeEnvelope(["success": true, "kind": "text", "value": url.absoluteString], responsesDir: responsesDir, requestId: requestId)
            return
        }

        if let rawValue {
            let jsonCandidate = serializeToJSONObject(rawValue, depth: 0)
            if let str = jsonCandidate as? String {
                writeEnvelope(["success": true, "kind": "text", "value": str], responsesDir: responsesDir, requestId: requestId)
                return
            }
            if let num = jsonCandidate as? NSNumber {
                let isBool = CFGetTypeID(num) == CFBooleanGetTypeID()
                let text = isBool ? (num.boolValue ? "true" : "false") : num.stringValue
                writeEnvelope(["success": true, "kind": "text", "value": text], responsesDir: responsesDir, requestId: requestId)
                return
            }
            if JSONSerialization.isValidJSONObject(jsonCandidate) {
                writeEnvelope(["success": true, "kind": "json", "value": jsonCandidate], responsesDir: responsesDir, requestId: requestId)
                return
            }
            writeEnvelope(["success": true, "kind": "text", "value": "\(rawValue)"], responsesDir: responsesDir, requestId: requestId)
            return
        }

        if let rawDialog, let dialogText = extractDialogString(rawDialog), !dialogText.isEmpty {
            writeEnvelope(["success": true, "kind": "text", "value": dialogText], responsesDir: responsesDir, requestId: requestId)
            return
        }

        writeEnvelope(["success": true, "kind": "empty"], responsesDir: responsesDir, requestId: requestId)
    }

    private static func serializeToJSONObject(_ value: Any, depth: Int) -> Any {
        if depth > 6 { return NSNull() }
        guard let unwrapped = unwrapOptional(value) else { return NSNull() }

        if let str = unwrapped as? String { return str }
        if let attr = unwrapped as? AttributedString { return String(attr.characters) }
        if let nsAttr = unwrapped as? NSAttributedString { return nsAttr.string }
        if let num = unwrapped as? NSNumber { return num }
        if let url = unwrapped as? URL { return url.absoluteString }
        if let date = unwrapped as? Date { return ISO8601DateFormatter().string(from: date) }
        if let list = unwrapped as? [Any] {
            return list.map { serializeToJSONObject($0, depth: depth + 1) }
        }
        if let dict = unwrapped as? [String: Any] {
            return dict.mapValues { serializeToJSONObject($0, depth: depth + 1) }
        }
        if unwrapped is any AppEntity {
            var entityDict: [String: Any] = [:]
            for child in Mirror(reflecting: unwrapped).children {
                guard let label = child.label else { continue }
                if label.hasPrefix("_"),
                   let container = Mirror(reflecting: child.value).children.first(where: { $0.label == "container" })?.value,
                   let inner = Mirror(reflecting: container).children.first?.value {
                    entityDict[String(label.dropFirst())] = serializeToJSONObject(inner, depth: depth + 1)
                } else if !label.hasPrefix("_") {
                    entityDict[label] = serializeToJSONObject(child.value, depth: depth + 1)
                }
            }
            return entityDict
        }
        return "\(unwrapped)"
    }

    private static func extractDialogString(_ dialog: Any) -> String? {
        for c1 in Mirror(reflecting: dialog).children where c1.label == "storage" {
            for c2 in Mirror(reflecting: c1.value).children {
                for c3 in Mirror(reflecting: c2.value).children {
                    if let nsStr = c3.value as? NSString {
                        return nsStr as String
                    }
                    if let str = c3.value as? String {
                        return str
                    }
                }
                if let nsStr = c2.value as? NSString {
                    return nsStr as String
                }
            }
        }
        return nil
    }

    private static func writeFailureEnvelope(_ message: String, responsesDir: String, requestId: String) {
        writeEnvelope([
            "success": false,
            "error": message.isEmpty ? "执行失败" : message
        ], responsesDir: responsesDir, requestId: requestId)
    }

    private static func writeEnvelope(_ dict: [String: Any], responsesDir: String, requestId: String) {
        try? FileManager.default.createDirectory(atPath: responsesDir, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: dict, options: []) else { return }
        let outURL = URL(fileURLWithPath: responsesDir).appendingPathComponent("\(requestId).json")
        try? data.write(to: outURL, options: [.atomic])
    }
}
