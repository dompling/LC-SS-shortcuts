import CoreFoundation
import Darwin
import Foundation

@available(iOS 17.0, *)
enum GuestShortcutBackgroundRunner {
    static let darwinPokeName = "com.kdt.livecontainer.shortcut-bridge.poke"

    struct AppContext {
        let containerName: String
        let isJITNeeded: Bool
        let isLockedOrHidden: Bool
        let docBookmark: Data?
        let lcHomePath: String?
        let scopedDocURL: URL?
    }

    final class Session: @unchecked Sendable {
        let ext: NSExtension
        let requestUUID: UUID?
        let pid: Int32
        private let scopedDocURL: URL?
        private let lock = NSLock()
        private var stopped = false
        private var _terminationReason: String?

        init(ext: NSExtension, requestUUID: UUID?, pid: Int32, scopedDocURL: URL?) {
            self.ext = ext
            self.requestUUID = requestUUID
            self.pid = pid
            self.scopedDocURL = scopedDocURL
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
            scopedDocURL?.stopAccessingSecurityScopedResource()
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
        let fm = FileManager.default
        let docBookmark = sharedDefaults?.data(forKey: "LCShortcutLogDocBookmark")
            ?? sharedDefaults?.data(forKey: "LCLaunchExtensionPrivateDocBookmark")

        var scopedDocURL: URL?
        var lcHomePath: String?
        if let docBookmark {
            var stale = false
            if let resolved = try? URL(
                resolvingBookmarkData: docBookmark,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), resolved.startAccessingSecurityScopedResource() {
                scopedDocURL = resolved
                lcHomePath = resolved.deletingLastPathComponent().path
            }
        }

        var candidateInfoURLs: [URL] = []
        if let scopedDocURL {
            candidateInfoURLs.append(
                scopedDocURL
                    .appendingPathComponent("Applications", isDirectory: true)
                    .appendingPathComponent(app.bundleFolderName, isDirectory: true)
                    .appendingPathComponent("LCAppInfo.plist")
            )
        }
        candidateInfoURLs.append(
            groupContainer
                .appendingPathComponent("LiveContainer/Applications", isDirectory: true)
                .appendingPathComponent(app.bundleFolderName, isDirectory: true)
                .appendingPathComponent("LCAppInfo.plist")
        )

        var appInfo: [String: Any]?
        for infoURL in candidateInfoURLs where fm.fileExists(atPath: infoURL.path) {
            if let data = try? Data(contentsOf: infoURL),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                appInfo = plist
                break
            }
        }

        guard let appInfo else {
            scopedDocURL?.stopAccessingSecurityScopedResource()
            return nil
        }

        var containerName = appInfo["LCDataUUID"] as? String
        if containerName == nil || containerName?.isEmpty == true {
            containerName = (appInfo["LCContainers"] as? [[String: Any]])?.first?["folderName"] as? String
        }
        guard let containerName, !containerName.isEmpty else {
            scopedDocURL?.stopAccessingSecurityScopedResource()
            return nil
        }

        let isJITNeeded = (appInfo["isJITNeeded"] as? Bool ?? false) || (appInfo["is32bit"] as? Bool ?? false)
        let isLockedOrHidden = (appInfo["isLocked"] as? Bool ?? false) || (appInfo["isHidden"] as? Bool ?? false)

        return AppContext(
            containerName: containerName,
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
        let ext: NSExtension
        do {
            ext = try resolveLiveProcessExtension()
        } catch {
            context.scopedDocURL?.stopAccessingSecurityScopedResource()
            throw error
        }
        ext.preferredLanguages = []

        var userInfo: [String: Any] = [
            "hostUrlScheme": "livecontainer.liveprocess",
            "selected": app.bundleFolderName,
            "selectedContainer": context.containerName,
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
            context.scopedDocURL?.stopAccessingSecurityScopedResource()
            throw LaunchAppExtensionError("LiveProcess 未返回有效请求标识")
        }

        let pid = ext.pid(forRequestIdentifier: reqUUID)
        let session = Session(ext: ext, requestUUID: reqUUID, pid: pid, scopedDocURL: context.scopedDocURL)
        weakSession = session

        earlyLock.lock()
        let pendingTerm = earlyTermination
        earlyLock.unlock()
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
        throw LaunchAppExtensionError("无法启动 LiveProcess 扩展：\(lastError?.localizedDescription ?? "未安装或未保留扩展")")
    }
}
