import CoreFoundation
import Darwin
import Foundation

@available(iOS 17.0, *)
enum GuestShortcutBackgroundRunner {
    static let darwinPokeName = "com.kdt.livecontainer.shortcut-bridge.poke"

    struct AppContext {
        let containerName: String
        let containerPath: String
        let scope: String
        let isJITNeeded: Bool
        let isLockedOrHidden: Bool
        let docBookmark: Data?
        let lcHomePath: String?
        let scopedDocURL: URL?
    }

    final class Session: @unchecked Sendable {
        let ext: NSExtension
        let pid: Int32
        private let lock = NSLock()
        private var stopped = false
        private var _terminationReason: String?

        init(ext: NSExtension, pid: Int32) {
            self.ext = ext
            self.pid = pid
        }

        var terminationReason: String? {
            lock.lock()
            defer { lock.unlock() }
            return _terminationReason
        }

        func recordTermination(_ reason: String) {
            lock.lock()
            if _terminationReason == nil {
                _terminationReason = reason
            }
            lock.unlock()
        }

        func stop() {
            lock.lock()
            if stopped {
                lock.unlock()
                return
            }
            stopped = true
            lock.unlock()

            ext._kill(9)
            if pid > 0 {
                kill(pid, SIGKILL)
            }
        }
    }

    /// Notify any already-running Guest App process (foreground or LiveProcess) to check pending requests.
    static func notifyRunningInstances() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(darwinPokeName as CFString),
            nil,
            nil,
            true
        )
    }

    /// Resolve container UUID, security-scoped Documents bookmark, and LC_HOME_PATH for the target Guest App.
    static func resolveAppContext(
        for app: GuestShortcutCatalog.App,
        groupContainer: URL,
        sharedDefaults: UserDefaults?
    ) -> AppContext? {
        // Reason: a stale first bookmark must not shadow a still-valid fallback.
        let bookmarkCandidates = ["LCShortcutLogDocBookmark", "LCLaunchExtensionPrivateDocBookmark"]
            .compactMap { sharedDefaults?.data(forKey: $0) }

        var docBookmark: Data?
        var scopedDocURL: URL?
        var lcHomePath: String?
        for candidate in bookmarkCandidates {
            var stale = false
            if let resolved = try? URL(
                resolvingBookmarkData: candidate,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), resolved.startAccessingSecurityScopedResource() {
                docBookmark = candidate
                scopedDocURL = resolved
                lcHomePath = resolved.deletingLastPathComponent().path
                break
            }
        }

        let sharedRoot = groupContainer.appendingPathComponent("LiveContainer", isDirectory: true)
        if app.id == GuestShortcutCatalog.sideStoreAppID {
            guard let scopedDocURL else { return nil }
            return AppContext(
                containerName: "",
                containerPath: scopedDocURL.appendingPathComponent("SideStore").standardizedFileURL.resolvingSymlinksInPath().path,
                scope: "builtin",
                isJITNeeded: false,
                isLockedOrHidden: false,
                docBookmark: docBookmark,
                lcHomePath: lcHomePath,
                scopedDocURL: scopedDocURL
            )
        }
        let scope = app.id.components(separatedBy: ":").first ?? ""
        guard scope == "private" || scope == "shared" else {
            scopedDocURL?.stopAccessingSecurityScopedResource()
            return nil
        }
        let appURLs = LCShortcutBridgeAppURLs(scopedDocURL, sharedRoot, app.bundleFolderName, scope)
        guard let infoURL = appURLs.first?.appendingPathComponent("LCAppInfo.plist"),
              let data = try? Data(contentsOf: infoURL),
              let appInfo = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            scopedDocURL?.stopAccessingSecurityScopedResource()
            return nil
        }

        var containerName = appInfo["LCDataUUID"] as? String
        if containerName == nil || containerName?.isEmpty == true {
            containerName = (appInfo["LCContainers"] as? [[String: Any]])?.first?["folderName"] as? String
        }
        guard let containerName, !containerName.isEmpty,
              (containerName as NSString).lastPathComponent == containerName,
              containerName != ".", containerName != ".." else {
            scopedDocURL?.stopAccessingSecurityScopedResource()
            return nil
        }

        let containerURL: URL
        let selectedContainer = (appInfo["LCContainers"] as? [[String: Any]])?.first { $0["folderName"] as? String == containerName }
        if let bookmark = selectedContainer?["bookmarkData"] as? Data {
            var stale = false
            guard let resolved = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
                scopedDocURL?.stopAccessingSecurityScopedResource()
                return nil
            }
            containerURL = resolved
        } else {
            guard let dataRoot = scope == "shared" ? sharedRoot : scopedDocURL else {
                scopedDocURL?.stopAccessingSecurityScopedResource()
                return nil
            }
            containerURL = dataRoot.appendingPathComponent("Data/Application").appendingPathComponent(containerName)
        }

        let isJITNeeded = (appInfo["isJITNeeded"] as? Bool ?? false) || (appInfo["is32bit"] as? Bool ?? false)
        let isLockedOrHidden = (appInfo["isLocked"] as? Bool ?? false) || (appInfo["isHidden"] as? Bool ?? false)

        return AppContext(
            containerName: containerName,
            containerPath: containerURL.standardizedFileURL.resolvingSymlinksInPath().path,
            scope: scope,
            isJITNeeded: isJITNeeded,
            isLockedOrHidden: isLockedOrHidden,
            docBookmark: docBookmark,
            lcHomePath: lcHomePath,
            scopedDocURL: scopedDocURL
        )
    }

    /// Spawn a headless LiveProcess extension instance to execute the Guest App's AppIntent silently in background.
    static func startLiveProcess(
        app: GuestShortcutCatalog.App,
        callbackURLString: String,
        context: AppContext
    ) async throws -> Session {
        try Task.checkCancellation()
        let ext = try resolveLiveProcessExtension()
        ext.preferredLanguages = []

        var userInfo: [String: Any] = [
            "hostUrlScheme": "livecontainer.liveprocess",
            "selected": app.bundleFolderName,
            "selectedContainer": context.containerName,
            "selectedAppScope": context.scope,
            "launchAppUrlScheme": callbackURLString,
            "bookmarks": context.docBookmark.map { [$0] } ?? []
        ]
        if let lcHomePath = context.lcHomePath {
            userInfo["lcHomePath"] = lcHomePath
        }

        let item = NSExtensionItem()
        item.userInfo = userInfo

        var earlyTermination: String?
        let earlyLock = NSLock()
        weak var weakSession: Session?

        ext.setRequestCancellationBlock { _, error in
            let msg = "cancelled: \(error?.localizedDescription ?? "unknown")"
            GuestShortcutLogger.log("LiveProcess", "后台扩展取消请求: \(msg)")
            earlyLock.lock()
            earlyTermination = msg
            earlyLock.unlock()
            weakSession?.recordTermination(msg)
        }
        ext.setRequestInterruptionBlock { _ in
            let msg = "interrupted"
            GuestShortcutLogger.log("LiveProcess", "后台扩展连接中断")
            earlyLock.lock()
            earlyTermination = msg
            earlyLock.unlock()
            weakSession?.recordTermination(msg)
        }

        let reqUUID = await ext.beginRequest(withInputItems: [item])
        guard let reqUUID else {
            ext._kill(9)
            throw GuestShortcutLaunchError("LiveProcess 未返回有效请求标识")
        }

        let pid = ext.pid(forRequestIdentifier: reqUUID)
        let session = Session(ext: ext, pid: pid)
        weakSession = session

        let pendingTerm = earlyLock.withLock { earlyTermination }
        if let pendingTerm {
            session.recordTermination(pendingTerm)
        }

        GuestShortcutLogger.log(
            "LiveProcess",
            "已启动后台静默进程 pid=\(pid) app=\(app.bundleFolderName) container=\(context.containerName)"
        )
        return session
    }

    private static func resolveLiveProcessExtension() throws -> NSExtension {
        var candidates: [String] = []
        if let extBundleID = Bundle.main.bundleIdentifier {
            let mainBundleID = (extBundleID as NSString).deletingPathExtension
            candidates.append("\(mainBundleID).LiveProcess")
        }
        if let teamID = LCSharedUtils.teamIdentifier(), !teamID.isEmpty {
            let lc1Candidate = "com.kdt.livecontainer.\(teamID).LiveProcess"
            if !candidates.contains(lc1Candidate) {
                candidates.append(lc1Candidate)
            }
        }

        var lastError: Error?
        for identifier in candidates {
            do {
                return try NSExtension(identifier: identifier)
            } catch {
                lastError = error
            }
        }
        throw GuestShortcutLaunchError("无法启动 LiveProcess 扩展：\(lastError?.localizedDescription ?? "未安装或未保留扩展")")
    }
}
