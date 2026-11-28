import AppIntents
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

@available(iOS 17.0, *)
struct GuestActionResultEntity: AppEntity, Transferable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "动作执行结果"
    static let defaultQuery = GuestActionResultQuery()

    let id: String

    @Property(title: "是否成功")
    var success: Bool

    @Property(title: "结果文本")
    var text: String

    @Property(title: "结果词典")
    var data: IntentFile?

    @Property(title: "错误信息")
    var errorMessage: String?

    @Property(title: "请求标识")
    var requestID: String

    init(
        success: Bool,
        text: String,
        data: IntentFile?,
        errorMessage: String?,
        requestID: String
    ) {
        self.id = requestID
        self.success = success
        self.text = text
        self.data = data
        self.errorMessage = errorMessage
        self.requestID = requestID
    }

    var summaryLine: String {
        let prefix = success ? "✅" : "❌"
        let body = text.isEmpty ? (errorMessage ?? (success ? "执行成功" : "执行失败")) : text
        return "\(prefix) \(body)"
    }

    var displayRepresentation: DisplayRepresentation {
        let status = success ? "执行成功" : "执行失败"
        return DisplayRepresentation(
            title: "\(summaryLine)",
            subtitle: "\(status) · \(requestID)"
        )
    }

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.summaryLine)
    }
}

@available(iOS 17.0, *)
struct GuestActionResultQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [GuestActionResultEntity] {
        identifiers.compactMap { GuestActionResultStore.load(requestID: $0) }
    }

    func suggestedEntities() async throws -> [GuestActionResultEntity] {
        []
    }
}

@available(iOS 17.0, *)
private enum GuestActionResultStore {
    private static let lock = NSLock()
    private static var memoryCache: [String: GuestActionResultEntity] = [:]

    static func save(_ entity: GuestActionResultEntity) {
        lock.lock()
        if memoryCache.count >= 64 {
            memoryCache.removeAll()
        }
        memoryCache[entity.id] = entity
        lock.unlock()

        guard let resultsDir = resultsDirectory() else { return }
        try? FileManager.default.createDirectory(at: resultsDir, withIntermediateDirectories: true)
        var record: [String: Any] = [
            "requestID": entity.requestID,
            "success": entity.success,
            "text": entity.text
        ]
        if let errorMessage = entity.errorMessage {
            record["errorMessage"] = errorMessage
        }
        if let rawData = entity.data?.data,
           let jsonString = String(data: rawData, encoding: .utf8) {
            record["dataJSON"] = jsonString
        }
        if let serialized = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) {
            let fileURL = resultsDir.appendingPathComponent("\(entity.requestID).json")
            try? serialized.write(to: fileURL, options: [.atomic])
        }
    }

    static func load(requestID: String) -> GuestActionResultEntity? {
        lock.lock()
        let cached = memoryCache[requestID]
        lock.unlock()
        if let cached {
            return cached
        }

        guard let resultsDir = resultsDirectory() else { return nil }
        let fileURL = resultsDir.appendingPathComponent("\(requestID).json")
        guard let raw = try? Data(contentsOf: fileURL),
              let dict = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else {
            return nil
        }

        let success = (dict["success"] as? Bool) ?? false
        let text = (dict["text"] as? String) ?? ""
        let errorMessage = dict["errorMessage"] as? String
        let dataFile: IntentFile?
        if let dataJSON = dict["dataJSON"] as? String, let bytes = dataJSON.data(using: .utf8) {
            dataFile = IntentFile(data: bytes, filename: "动作结果.json", type: .json)
        } else {
            dataFile = nil
        }
        let entity = GuestActionResultEntity(
            success: success,
            text: text,
            data: dataFile,
            errorMessage: errorMessage,
            requestID: requestID
        )
        lock.lock()
        memoryCache[requestID] = entity
        lock.unlock()
        return entity
    }

    static func resultsDirectory() -> URL? {
        guard let appGroupID = LCSharedUtils.appGroupID(),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            return nil
        }
        return container.appendingPathComponent("LiveContainer/ShortcutBridge/results", isDirectory: true)
    }
}

@available(iOS 17.0, *)
enum GuestShortcutBridge {
    private static let staleFileInterval: TimeInterval = 600
    private static let maxResponseWaitSeconds: TimeInterval = 20
    private static let pollIntervalNanoseconds: UInt64 = 150_000_000

    static func execute(
        app: GuestShortcutCatalog.App,
        action: GuestShortcutCatalog.Action,
        parameters: [String: Any],
        launchAppIfNeeded: Bool
    ) async throws -> GuestActionResultEntity {
        let result = try await executeInternal(
            app: app,
            action: action,
            parameters: parameters,
            launchAppIfNeeded: launchAppIfNeeded
        )
        // Reason: Persist result so Shortcuts' immediate EntityQuery lookup renders human-readable summary instead of raw UUID.
        GuestActionResultStore.save(result)
        return result
    }

    private static func executeInternal(
        app: GuestShortcutCatalog.App,
        action: GuestShortcutCatalog.Action,
        parameters: [String: Any],
        launchAppIfNeeded: Bool
    ) async throws -> GuestActionResultEntity {
        let requestID = UUID().uuidString

        if app.id == GuestShortcutCatalog.builtinTestAppID || action.id == GuestShortcutCatalog.builtinTestActionID {
            return try executeBuiltinTest(
                app: app,
                action: action,
                parameters: parameters,
                requestID: requestID
            )
        }

        guard let appGroupID = LCSharedUtils.appGroupID(),
              let groupContainer = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            throw ArgumentError(message: "无法访问共享应用组容器，请确认 LiveContainer 与扩展已使用相同应用组正确签名。")
        }

        let bridgeRoot = groupContainer.appendingPathComponent("LiveContainer/ShortcutBridge", isDirectory: true)
        let requestsDir = bridgeRoot.appendingPathComponent("requests", isDirectory: true)
        let responsesDir = bridgeRoot.appendingPathComponent("responses", isDirectory: true)
        let resultsDir = bridgeRoot.appendingPathComponent("results", isDirectory: true)
        try FileManager.default.createDirectory(at: requestsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: responsesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resultsDir, withIntermediateDirectories: true)

        cleanupExpiredFiles(in: requestsDir)
        cleanupExpiredFiles(in: responsesDir)
        cleanupExpiredFiles(in: resultsDir)

        let requestURL = requestsDir.appendingPathComponent("\(requestID).json")
        let responseURL = responsesDir.appendingPathComponent("\(requestID).json")

        var parameterTypes: [String: Any] = [:]
        for field in action.fields where parameters[field.id] != nil {
            parameterTypes[field.id] = field.runtimeType.bridgeDescriptor
        }

        let formatter = ISO8601DateFormatter()
        let requestPayload: [String: Any] = [
            "version": 1,
            "requestId": requestID,
            "appId": app.id,
            "appName": app.name,
            "bundleIdentifier": app.bundleIdentifier,
            "bundleFolderName": app.bundleFolderName,
            "actionId": action.id,
            "actionName": action.name,
            "bundlePath": action.bundlePath,
            "intentIdentifier": action.intentIdentifier,
            "mangledTypeName": action.mangledTypeName ?? "",
            "openAppWhenRun": action.openAppWhenRun,
            "parameters": parameters,
            "parameterTypes": parameterTypes,
            "createdAt": formatter.string(from: Date())
        ]

        let requestData = try JSONSerialization.data(withJSONObject: requestPayload, options: [.sortedKeys])
        try requestData.write(to: requestURL, options: [.atomic])

        if !launchAppIfNeeded {
            if let existing = try readResponseIfAvailable(at: responseURL, requestID: requestID) {
                cleanupBridgePair(requestURL: requestURL, responseURL: responseURL)
                return existing
            }
            let queuedFile = try GuestShortcutArguments.file(
                [
                    "queued": true,
                    "requestId": requestID,
                    "appId": app.id,
                    "intentIdentifier": action.intentIdentifier,
                    "parameters": parameters
                ],
                filename: "动作结果.json"
            )
            return GuestActionResultEntity(
                success: true,
                text: "已写入「\(app.name) · \(action.name)」桥接请求（未自动启动应用）。",
                data: queuedFile,
                errorMessage: nil,
                requestID: requestID
            )
        }

        let launchURL = try makeLaunchURL(for: app, requestID: requestID)
        try await GuestAppLauncher.launch(url: launchURL)

        let deadline = Date().addingTimeInterval(maxResponseWaitSeconds)
        while Date() < deadline {
            if let response = try readResponseIfAvailable(at: responseURL, requestID: requestID) {
                cleanupBridgePair(requestURL: requestURL, responseURL: responseURL)
                return response
            }
            try await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }

        if let finalResponse = try readResponseIfAvailable(at: responseURL, requestID: requestID) {
            cleanupBridgePair(requestURL: requestURL, responseURL: responseURL)
            return finalResponse
        }

        let timeoutError = "等待「\(app.name)」返回「\(action.name)」结果超时（\(Int(maxResponseWaitSeconds)) 秒）。请检查该应用是否禁用了 TweakLoader。"
        let diagnosticData = try GuestShortcutArguments.file(
            [
                "requestId": requestID,
                "timedOut": true,
                "appName": app.name,
                "actionName": action.name,
                "parameters": parameters
            ],
            filename: "动作结果.json"
        )
        return GuestActionResultEntity(
            success: false,
            text: timeoutError,
            data: diagnosticData,
            errorMessage: timeoutError,
            requestID: requestID
        )
    }

    private static func executeBuiltinTest(
        app: GuestShortcutCatalog.App,
        action: GuestShortcutCatalog.Action,
        parameters: [String: Any],
        requestID: String
    ) throws -> GuestActionResultEntity {
        let message = (parameters["message"] as? String) ?? ""
        let count = (parameters["count"] as? Int) ?? 1
        let mode = (parameters["mode"] as? String) ?? "fast"
        let enabled = (parameters["enabled"] as? Bool) ?? true
        let endpoint = parameters["endpoint"] as? String

        let summaryText = "[\(mode)] \(message) ×\(count)（开关：\(enabled ? "开" : "关")）"
        var payload: [String: Any] = [
            "requestId": requestID,
            "appId": app.id,
            "actionId": action.id,
            "summary": summaryText,
            "parameters": parameters
        ]
        if let endpoint {
            payload["endpoint"] = endpoint
        }

        let resultFile = try GuestShortcutArguments.file(payload, filename: "动作结果.json")
        return GuestActionResultEntity(
            success: true,
            text: summaryText,
            data: resultFile,
            errorMessage: nil,
            requestID: requestID
        )
    }

    private static func makeLaunchURL(for app: GuestShortcutCatalog.App, requestID: String) throws -> URL {
        if app.id == GuestShortcutCatalog.sideStoreAppID {
            var components = URLComponents()
            components.scheme = "sidestore"
            components.host = "shortcut-bridge"
            components.queryItems = [URLQueryItem(name: "requestId", value: requestID)]
            guard let url = components.url else {
                throw ArgumentError(message: "无法构造 SideStore 动作桥接链接。")
            }
            return url
        }

        var guestCallback = URLComponents()
        guestCallback.scheme = "livecontainer-shortcut"
        guestCallback.host = "execute"
        guestCallback.queryItems = [URLQueryItem(name: "requestId", value: requestID)]
        guard let callbackString = guestCallback.url?.absoluteString else {
            throw ArgumentError(message: "无法构造应用动作回调链接。")
        }

        let encodedCallback = Data(callbackString.utf8).base64EncodedString()
        var launchComponents = URLComponents()
        launchComponents.scheme = "livecontainer"
        launchComponents.host = "livecontainer-launch"
        launchComponents.queryItems = [
            URLQueryItem(name: "bundle-name", value: app.bundleFolderName),
            URLQueryItem(name: "open-url", value: encodedCallback)
        ]
        guard let launchURL = launchComponents.url else {
            throw ArgumentError(message: "无法构造 LiveContainer 启动链接。")
        }
        return launchURL
    }

    private static func readResponseIfAvailable(
        at responseURL: URL,
        requestID: String
    ) throws -> GuestActionResultEntity? {
        guard FileManager.default.fileExists(atPath: responseURL.path),
              let rawData = try? Data(contentsOf: responseURL),
              !rawData.isEmpty,
              let parsed = try? JSONSerialization.jsonObject(with: rawData),
              let dict = parsed as? [String: Any] else {
            return nil
        }

        let success = (dict["success"] as? Bool) ?? false
        let errorText = (dict["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let text = (dict["text"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? errorText
            ?? (success ? "动作执行完成。" : "动作执行失败。")

        let dataFile: IntentFile?
        if let dataObj = dict["data"], !(dataObj is NSNull) {
            if JSONSerialization.isValidJSONObject(dataObj) {
                let encoded = try JSONSerialization.data(withJSONObject: dataObj, options: [.sortedKeys])
                dataFile = IntentFile(data: encoded, filename: "动作结果.json", type: .json)
            } else {
                let wrapped = try GuestShortcutArguments.encodeJSON(["value": "\(dataObj)"])
                dataFile = IntentFile(data: wrapped, filename: "动作结果.json", type: .json)
            }
        } else {
            dataFile = nil
        }

        return GuestActionResultEntity(
            success: success,
            text: text,
            data: dataFile,
            errorMessage: errorText,
            requestID: requestID
        )
    }

    private static func cleanupExpiredFiles(in directory: URL) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-staleFileInterval)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .creationDateKey]
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else {
            return
        }
        for fileURL in files {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  let timestamp = values.contentModificationDate ?? values.creationDate else {
                continue
            }
            if timestamp < cutoff {
                try? fm.removeItem(at: fileURL)
            }
        }
    }

    private static func cleanupBridgePair(requestURL: URL, responseURL: URL) {
        try? FileManager.default.removeItem(at: requestURL)
        try? FileManager.default.removeItem(at: responseURL)
    }
}
