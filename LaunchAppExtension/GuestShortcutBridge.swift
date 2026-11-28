import AppIntents
import Foundation
import UniformTypeIdentifiers

@available(iOS 17.0, *)
enum GuestShortcutBridge {
    private static let staleFileInterval: TimeInterval = 600
    private static let maxResponseWaitSeconds: TimeInterval = 20
    private static let pollIntervalNanoseconds: UInt64 = 150_000_000

    /// Execute the selected guest action and return the app's native result as-is (nil when Void, throws on failure).
    static func execute(
        app: GuestShortcutCatalog.App,
        action: GuestShortcutCatalog.Action,
        parameters: [String: Any],
        launchAppIfNeeded: Bool
    ) async throws -> IntentFile? {
        if app.id == GuestShortcutCatalog.builtinTestAppID || action.id == GuestShortcutCatalog.builtinTestActionID {
            GuestShortcutLogger.log("RunAction", "执行内置测试动作: \(action.name) params=\(parameters)")
            GuestShortcutLogger.writeSnapshot([
                "app": app.name,
                "action": action.name,
                "parameters": parameters,
                "outputKind": "json",
                "status": "builtin_success"
            ])
            return try GuestShortcutArguments.file(parameters, filename: "result.json")
        }

        guard let appGroupID = LCSharedUtils.appGroupID(),
              let groupContainer = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            GuestShortcutLogger.log("RunAction", "错误: 无法访问共享应用组容器")
            throw ArgumentError(message: "无法访问共享应用组容器，请确认 LiveContainer 与扩展已使用相同应用组正确签名。")
        }

        let requestID = UUID().uuidString
        let startTime = Date()
        GuestShortcutLogger.log(
            "RunAction",
            "开始请求 id=\(requestID) app=\(app.name)(\(app.id)) action=\(action.name)(\(action.intentIdentifier)) hasDeclaredOutput=\(action.hasDeclaredOutput) launchAppIfNeeded=\(launchAppIfNeeded) params=\(parameters)"
        )
        let bridgeRoot = groupContainer.appendingPathComponent("LiveContainer/ShortcutBridge", isDirectory: true)
        let requestsDir = bridgeRoot.appendingPathComponent("requests", isDirectory: true)
        let responsesDir = bridgeRoot.appendingPathComponent("responses", isDirectory: true)
        try FileManager.default.createDirectory(at: requestsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: responsesDir, withIntermediateDirectories: true)

        cleanupExpiredFiles(in: requestsDir)
        cleanupExpiredFiles(in: responsesDir)

        let requestURL = requestsDir.appendingPathComponent("\(requestID).json")
        let responseURL = responsesDir.appendingPathComponent("\(requestID).json")
        let binaryURL = responsesDir.appendingPathComponent("\(requestID).bin")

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
            "fullyQualifiedTypeName": action.fullyQualifiedTypeName ?? "",
            "openAppWhenRun": action.openAppWhenRun,
            "hasDeclaredOutput": action.hasDeclaredOutput,
            "parameters": parameters,
            "parameterTypes": parameterTypes,
            "createdAt": formatter.string(from: Date())
        ]

        let requestData = try JSONSerialization.data(withJSONObject: requestPayload, options: [.sortedKeys])
        try requestData.write(to: requestURL, options: [.atomic])

        if !launchAppIfNeeded {
            GuestShortcutLogger.log("RunAction", "launchAppIfNeeded=false，仅检查已有响应 id=\(requestID)")
            if let outcome = try GuestShortcutResponseDecoder.decode(responseURL: responseURL, binaryURL: binaryURL) {
                cleanupBridgeFiles(requestURL: requestURL, responseURL: responseURL, binaryURL: binaryURL)
                return try outcome.get()
            }
            GuestShortcutLogger.log("RunAction", "未启动应用且暂无响应，返回 nil id=\(requestID)")
            return nil
        }

        let launchURL = try makeLaunchURL(for: app, requestID: requestID)
        GuestShortcutLogger.log("RunAction", "唤起目标应用 id=\(requestID) url=\(launchURL.absoluteString)")
        try await GuestAppLauncher.launch(url: launchURL)

        let deadline = Date().addingTimeInterval(maxResponseWaitSeconds)
        while Date() < deadline {
            if let outcome = try GuestShortcutResponseDecoder.decode(responseURL: responseURL, binaryURL: binaryURL) {
                let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
                cleanupBridgeFiles(requestURL: requestURL, responseURL: responseURL, binaryURL: binaryURL)
                let output = try outcome.get()
                GuestShortcutLogger.log(
                    "RunAction",
                    "收到响应 id=\(requestID) 耗时=\(elapsedMs)ms outputBytes=\(output?.data.count ?? 0) filename=\(output?.filename ?? "nil(Void无返回值)")"
                )
                return output
            }
            try await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }

        if let finalOutcome = try GuestShortcutResponseDecoder.decode(responseURL: responseURL, binaryURL: binaryURL) {
            let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
            cleanupBridgeFiles(requestURL: requestURL, responseURL: responseURL, binaryURL: binaryURL)
            let output = try finalOutcome.get()
            GuestShortcutLogger.log(
                "RunAction",
                "收到最终响应 id=\(requestID) 耗时=\(elapsedMs)ms outputBytes=\(output?.data.count ?? 0) filename=\(output?.filename ?? "nil(Void无返回值)")"
            )
            return output
        }

        cleanupBridgeFiles(requestURL: requestURL, responseURL: responseURL, binaryURL: binaryURL)
        GuestShortcutLogger.log("RunAction", "等待响应超时 id=\(requestID) app=\(app.name) action=\(action.name)")
        throw ArgumentError(message: "等待「\(app.name)」返回「\(action.name)」结果超时（\(Int(maxResponseWaitSeconds)) 秒）。请检查应用是否禁用了 TweakLoader。")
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

    private static func cleanupBridgeFiles(requestURL: URL, responseURL: URL, binaryURL: URL) {
        try? FileManager.default.removeItem(at: requestURL)
        try? FileManager.default.removeItem(at: responseURL)
        try? FileManager.default.removeItem(at: binaryURL)
    }
}
