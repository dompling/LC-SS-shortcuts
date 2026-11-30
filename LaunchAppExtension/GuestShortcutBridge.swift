import AppIntents
import Foundation
import UniformTypeIdentifiers

@available(iOS 17.0, *)
enum GuestShortcutBridge {
    private static let staleFileInterval: TimeInterval = 600
    private static let maxResponseWaitSeconds: TimeInterval = 20
    private static let runningPokeWaitSeconds: TimeInterval = 1.2
    private static let pollIntervalNanoseconds: UInt64 = 150_000_000

    /// Execute the selected guest action and return the app's native result as-is (nil when Void, throws on failure).
    static func execute(
        app: GuestShortcutCatalog.App,
        action: GuestShortcutCatalog.Action,
        parameters: [String: Any],
        launchAppIfNeeded: Bool
    ) async throws -> IntentFile? {
        try Task.checkCancellation()
        if app.id == GuestShortcutCatalog.builtinTestAppID || action.id == GuestShortcutCatalog.builtinTestActionID {
            GuestShortcutLogger.log(
                "RunAction",
                "执行内置测试动作: \(action.name) params=\(GuestShortcutArguments.redactedSummary(parameters))"
            )
            GuestShortcutLogger.writeSnapshot([
                "app": app.name,
                "action": action.name,
                "parameters": GuestShortcutArguments.redactedParameters(parameters),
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
            "开始请求 id=\(requestID) app=\(app.name)(\(app.id)) action=\(action.name)(\(action.intentIdentifier)) openAppWhenRun=\(action.openAppWhenRun) hasDeclaredOutput=\(action.hasDeclaredOutput) openInForeground=\(launchAppIfNeeded) params=\(GuestShortcutArguments.redactedSummary(parameters))"
        )

        let bridgeRoot = groupContainer.appendingPathComponent("LiveContainer/ShortcutBridge", isDirectory: true)
        let requestsDir = bridgeRoot.appendingPathComponent("requests", isDirectory: true)
        let responsesDir = bridgeRoot.appendingPathComponent("responses", isDirectory: true)
        try FileManager.default.createDirectory(at: requestsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: responsesDir, withIntermediateDirectories: true)

        cleanupExpiredFiles(in: requestsDir)
        cleanupExpiredFiles(in: responsesDir)

        guard let context = GuestShortcutBackgroundRunner.resolveAppContext(
            for: app,
            groupContainer: groupContainer,
            sharedDefaults: UserDefaults(suiteName: appGroupID)
        ) else {
            throw ArgumentError(message: "无法确定所选应用的数据容器。请先打开 LiveContainer，并确认应用和数据容器仍然可用。")
        }
        defer { context.scopedDocURL?.stopAccessingSecurityScopedResource() }
        guard !context.isLockedOrHidden else {
            throw ArgumentError(message: "所选应用已隐藏或加锁，请先在 LiveContainer 中解锁后重新选择。")
        }
        let files = GuestShortcutRequestFiles(requestsDirectory: requestsDir, responsesDirectory: responsesDir, requestID: requestID)
        let requestURL = files.requestURL
        let responseURL = files.responseURL
        let binaryURL = files.binaryURL
        let forceForeground = launchAppIfNeeded || action.openAppWhenRun || app.id == GuestShortcutCatalog.sideStoreAppID

        var parameterTypes: [String: Any] = [:]
        for field in action.fields where parameters[field.id] != nil {
            parameterTypes[field.id] = field.runtimeType.bridgeDescriptor
        }

        let formatter = ISO8601DateFormatter()
        let requestPayload: [String: Any] = [
            "version": 2,
            "requestId": requestID,
            "appId": app.id,
            "appName": app.name,
            "bundleIdentifier": app.bundleIdentifier,
            "bundleFolderName": app.bundleFolderName,
            "appScope": context.scope,
            "containerPath": context.containerPath,
            "containerName": context.containerName,
            "requiresForeground": forceForeground,
            "expiresAt": startTime.addingTimeInterval(maxResponseWaitSeconds * 2 + runningPokeWaitSeconds).timeIntervalSince1970,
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
        guard requestData.count <= GuestShortcutArguments.maxPayloadBytes else {
            throw ArgumentError(message: "参数内容超过 32MB 上限。")
        }
        let callbackString = try makeGuestCallbackString(requestID: requestID)
        let launchURL = try makeLaunchURL(for: app, context: context, requestID: requestID, callbackString: callbackString)
        return try await files.run(requestData: requestData) {
            if !forceForeground {
                if let bgOutcome = try await tryExecuteInBackground(
                    app: app,
                    action: action,
                    requestID: requestID,
                    callbackString: callbackString,
                    context: context,
                    requestURL: requestURL,
                    responseURL: responseURL,
                    binaryURL: binaryURL,
                    startTime: startTime
                ) {
                    return try bgOutcome.get()
                }
            }

            GuestShortcutLogger.log(
                "RunAction",
                "前台唤起目标应用 id=\(requestID) openAppWhenRun=\(action.openAppWhenRun) openInForeground=\(launchAppIfNeeded) url=\(launchURL.absoluteString)"
            )
            try Task.checkCancellation()
            try await GuestAppLauncher.launch(url: launchURL)

            if let outcome = try await waitForResponse(
                timeout: maxResponseWaitSeconds,
                responseURL: responseURL,
                binaryURL: binaryURL
            ) {
                let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
                let output = try outcome.get()
                GuestShortcutLogger.log(
                    "RunAction",
                    "收到前台响应 id=\(requestID) 耗时=\(elapsedMs)ms outputBytes=\(output?.data.count ?? 0) filename=\(output?.filename ?? "nil(Void无返回值)")"
                )
                return output
            }

            GuestShortcutLogger.log("RunAction", "等待响应超时 id=\(requestID) app=\(app.name) action=\(action.name)")
            throw ArgumentError(message: "等待「\(app.name)」返回「\(action.name)」结果超时（\(Int(maxResponseWaitSeconds)) 秒）。请检查应用是否禁用了 TweakLoader。")
        }
    }

    /// Attempt silent execution via an active process or headless LiveProcess. Returns nil only when fallback to foreground is required.
    private static func tryExecuteInBackground(
        app: GuestShortcutCatalog.App,
        action: GuestShortcutCatalog.Action,
        requestID: String,
        callbackString: String,
        context: GuestShortcutBackgroundRunner.AppContext,
        requestURL: URL,
        responseURL: URL,
        binaryURL: URL,
        startTime: Date
    ) async throws -> Result<IntentFile?, ArgumentError>? {
        try Task.checkCancellation()
        if let runningScheme = LCSharedUtils.getContainerUsingLCScheme(withFolderName: context.containerName) {
            GuestShortcutLogger.log("RunAction", "目标应用容器已在运行(\(runningScheme))，发送后台通知触发执行 id=\(requestID)")
            GuestShortcutBackgroundRunner.notifyRunningInstances()
            if let outcome = try await waitForResponse(
                timeout: runningPokeWaitSeconds,
                responseURL: responseURL,
                binaryURL: binaryURL
            ) {
                let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
                GuestShortcutLogger.log("RunAction", "收到已运行实例后台响应 id=\(requestID) 耗时=\(elapsedMs)ms")
                return outcome
            }
            GuestShortcutLogger.log("RunAction", "已运行实例(\(runningScheme))处于系统挂起状态未响应，回退前台唤起 id=\(requestID)")
            return nil
        }

        if context.isJITNeeded || context.isLockedOrHidden {
            GuestShortcutLogger.log("RunAction", "目标应用需要 JIT 或已加锁，回退前台唤起 id=\(requestID)")
            return nil
        }

        let session: GuestShortcutBackgroundRunner.Session
        try Task.checkCancellation()
        do {
            session = try await GuestShortcutBackgroundRunner.startLiveProcess(
                app: app,
                callbackURLString: callbackString,
                context: context
            )
        } catch {
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: requestURL.deletingPathExtension().appendingPathExtension("claim").path) {
                throw ArgumentError(message: "应用已接收动作请求，但后台连接已断开。为避免重复执行，本次不会自动重试。")
            }
            GuestShortcutLogger.log("RunAction", "LiveProcess 启动失败(\(error.localizedDescription))，回退前台唤起 id=\(requestID)")
            return nil
        }
        defer { session.stop() }

        let deadline = Date().addingTimeInterval(maxResponseWaitSeconds)
        while Date() < deadline {
            if let outcome = try GuestShortcutResponseDecoder.decode(responseURL: responseURL, binaryURL: binaryURL) {
                let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
                session.stop()
                GuestShortcutLogger.log("RunAction", "收到 LiveProcess 后台静默响应 id=\(requestID) 耗时=\(elapsedMs)ms")
                return outcome
            }
            if let termReason = session.terminationReason {
                if let finalCheck = try GuestShortcutResponseDecoder.decode(responseURL: responseURL, binaryURL: binaryURL) {
                    let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
                    session.stop()
                    GuestShortcutLogger.log("RunAction", "收到 LiveProcess 退出前响应 id=\(requestID) 耗时=\(elapsedMs)ms")
                    return finalCheck
                }
                if FileManager.default.fileExists(atPath: requestURL.deletingPathExtension().appendingPathExtension("claim").path) {
                    throw ArgumentError(message: "应用已开始执行动作，但后台进程提前结束。为避免重复执行，本次不会自动重试。")
                }
                GuestShortcutLogger.log("RunAction", "LiveProcess 提前终止(\(termReason))，回退前台唤起 id=\(requestID)")
                return nil
            }
            try await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }

        GuestShortcutLogger.log("RunAction", "LiveProcess 后台等待响应超时 id=\(requestID)")
        throw ArgumentError(message: "等待「\(app.name)」在后台返回「\(action.name)」结果超时（\(Int(maxResponseWaitSeconds)) 秒）。")
    }

    private static func waitForResponse(
        timeout: TimeInterval,
        responseURL: URL,
        binaryURL: URL
    ) async throws -> Result<IntentFile?, ArgumentError>? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let outcome = try GuestShortcutResponseDecoder.decode(responseURL: responseURL, binaryURL: binaryURL) {
                return outcome
            }
            try await Task.sleep(nanoseconds: pollIntervalNanoseconds)
        }
        return try GuestShortcutResponseDecoder.decode(responseURL: responseURL, binaryURL: binaryURL)
    }

    private static func makeGuestCallbackString(requestID: String) throws -> String {
        var guestCallback = URLComponents()
        guestCallback.scheme = "livecontainer-shortcut"
        guestCallback.host = "execute"
        guestCallback.queryItems = [URLQueryItem(name: "requestId", value: requestID)]
        guard let callbackString = guestCallback.url?.absoluteString else {
            throw ArgumentError(message: "无法构造应用动作回调链接。")
        }
        return callbackString
    }

    private static func makeLaunchURL(
        for app: GuestShortcutCatalog.App,
        context: GuestShortcutBackgroundRunner.AppContext,
        requestID: String,
        callbackString: String
    ) throws -> URL {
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

        let encodedCallback = Data(callbackString.utf8).base64EncodedString()
        var launchComponents = URLComponents()
        launchComponents.scheme = "livecontainer"
        launchComponents.host = "livecontainer-launch"
        launchComponents.queryItems = [
            URLQueryItem(name: "bundle-name", value: app.bundleFolderName),
            URLQueryItem(name: "bundle-scope", value: context.scope),
            URLQueryItem(name: "container-folder-name", value: context.containerName),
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

}
