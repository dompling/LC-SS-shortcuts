import AppIntents
import CoreFoundation
import Foundation
#if canImport(UIKit)
import UIKit
#endif

private struct AnyEncodableBox: Encodable {
    let base: any Encodable
    func encode(to encoder: any Encoder) throws {
        try base.encode(to: encoder)
    }
}

@available(iOS 16.0, *)
@objc(LCShortcutBridgeGuestLogger)
public final class ShortcutBridgeGuestLogger: NSObject {
    private static let maxLogBytes = 512 * 1024
    private static let lock = NSLock()

    @objc(logStage:message:)
    public static func log(_ stage: String, _ message: String) {
        lock.lock()
        defer { lock.unlock() }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let appTag = Bundle.main.bundleIdentifier ?? "guest"
        let line = "[\(formatter.string(from: Date()))] [Guest:\(appTag)/\(stage)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        let dirs = logDirectories()
        syncExtensionLogsToDocumentsIfNeeded(dirs: dirs)
        for dir in dirs {
            appendLogData(data, to: dir.appendingPathComponent("shortcuts.log"))
        }
    }

    public static func writeSnapshot(_ payload: [String: Any]) {
        lock.lock()
        defer { lock.unlock() }

        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        for dir in logDirectories() {
            try? data.write(to: dir.appendingPathComponent("latest_execution.json"), options: [.atomic])
        }
    }

    private static func logDirectories() -> [URL] {
        let fm = FileManager.default
        var dirs: [URL] = []

        // 1. LiveContainer's visible Files app directory: "我的 iPhone -> LiveContainer/ShortcutLogs"
        let homeEnv = getenv("LC_HOME_PATH") ?? getenv("LP_HOME_PATH")
        if let homeEnv {
            let lcHome = String(cString: homeEnv)
            if !lcHome.isEmpty {
                let docLogs = URL(fileURLWithPath: lcHome)
                    .appendingPathComponent("Documents/ShortcutLogs", isDirectory: true)
                try? fm.createDirectory(at: docLogs, withIntermediateDirectories: true)
                dirs.append(docLogs)
            }
        }

        // 2. Shared App Group directory: "<AppGroup>/LiveContainer/ShortcutLogs"
        if let udClass = UserDefaults.self as AnyObject?,
           udClass.responds(to: NSSelectorFromString("lcAppGroupPath")),
           let groupPath = udClass.perform(NSSelectorFromString("lcAppGroupPath"))?.takeUnretainedValue() as? String,
           !groupPath.isEmpty {
            let groupLogs = URL(fileURLWithPath: groupPath)
                .appendingPathComponent("LiveContainer/ShortcutLogs", isDirectory: true)
            try? fm.createDirectory(at: groupLogs, withIntermediateDirectories: true)
            if !dirs.contains(groupLogs) {
                dirs.append(groupLogs)
            }
        }
        return dirs
    }

    /// Ensure extension-side logs written only to App Group (before bookmark existed) also appear in Documents/ShortcutLogs.
    private static func syncExtensionLogsToDocumentsIfNeeded(dirs: [URL]) {
        guard dirs.count >= 2 else { return }
        let docLog = dirs[0].appendingPathComponent("shortcuts.log")
        let groupLog = dirs[1].appendingPathComponent("shortcuts.log")
        let fm = FileManager.default
        if !fm.fileExists(atPath: docLog.path), fm.fileExists(atPath: groupLog.path) {
            try? fm.copyItem(at: groupLog, to: docLog)
        }
    }

    private static func appendLogData(_ data: Data, to fileURL: URL) {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? Int,
           size > maxLogBytes,
           let existing = try? Data(contentsOf: fileURL) {
            try? existing.suffix(maxLogBytes / 2).write(to: fileURL, options: [.atomic])
        }
        if fm.fileExists(atPath: fileURL.path),
           let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL, options: [.atomic])
        }
    }

    #if canImport(UIKit)
    private static let darwinObserverToken = NSObject()
    private static var darwinUrlHandler: (@Sendable (NSURL) -> Void)?
    private static var darwinIsSideStore = false

    @objc(installLifecycleHooksWithIsLiveProcess:isSideStore:urlHandler:)
    public static func installLifecycleHooks(
        isLiveProcess: Bool,
        isSideStore: Bool,
        urlHandler: @escaping @Sendable (NSURL) -> Void
    ) {
        darwinUrlHandler = urlHandler
        darwinIsSideStore = isSideStore

        let triggerLaunchURL: @Sendable (String) -> Void = { source in
            guard let udClass = UserDefaults.self as AnyObject?,
                  udClass.responds(to: NSSelectorFromString("lcLaunchURL")),
                  let launchText = udClass.perform(NSSelectorFromString("lcLaunchURL"))?.takeUnretainedValue() as? String,
                  !launchText.isEmpty,
                  let url = NSURL(string: launchText) else {
                return
            }
            Self.log("Lifecycle", "检测到启动桥接链接(\(source)): \(launchText)")
            urlHandler(url)
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            triggerLaunchURL("didBecomeActive")
        }

        if isLiveProcess {
            log("LiveProcess", "已在后台静默进程加载 ShortcutBridge")
            NotificationCenter.default.addObserver(
                forName: UIApplication.didFinishLaunchingNotification,
                object: nil,
                queue: .main
            ) { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    triggerLaunchURL("LiveProcess.didFinishLaunching")
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                triggerLaunchURL("LiveProcess.fallbackTimer")
                Self.scanPendingRequests()
            }
        }

        let callback: CFNotificationCallback = { _, _, _, _, _ in
            ShortcutBridgeGuestLogger.scanPendingRequests()
        }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(darwinObserverToken).toOpaque(),
            callback,
            "com.kdt.livecontainer.shortcut-bridge.poke" as CFString,
            nil,
            .deliverImmediately
        )
    }

    private static func scanPendingRequests() {
        guard let handler = darwinUrlHandler,
              let udClass = UserDefaults.self as AnyObject?,
              udClass.responds(to: NSSelectorFromString("lcAppGroupPath")),
              let groupPath = udClass.perform(NSSelectorFromString("lcAppGroupPath"))?.takeUnretainedValue() as? String,
              !groupPath.isEmpty else {
            return
        }
        let bridgeRoot = URL(fileURLWithPath: groupPath).appendingPathComponent("LiveContainer/ShortcutBridge", isDirectory: true)
        let requestsDir = bridgeRoot.appendingPathComponent("requests", isDirectory: true)
        let responsesDir = bridgeRoot.appendingPathComponent("responses", isDirectory: true)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: requestsDir, includingPropertiesForKeys: nil) else { return }

        let currentBundleId = Bundle.main.bundleIdentifier ?? ""
        let currentFolder = Bundle.main.bundleURL.lastPathComponent

        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let requestId = json["requestId"] as? String,
                  !requestId.isEmpty else {
                continue
            }
            let responseFile = responsesDir.appendingPathComponent("\(requestId).json")
            if fm.fileExists(atPath: responseFile.path) { continue }

            let targetAppId = (json["appId"] as? String) ?? ""
            let targetBundleId = (json["bundleIdentifier"] as? String) ?? ""
            let targetFolder = (json["bundleFolderName"] as? String) ?? ""

            let matches = (darwinIsSideStore && targetAppId == "builtin:SideStore")
                || (!currentBundleId.isEmpty && targetBundleId == currentBundleId)
                || (!currentFolder.isEmpty && targetFolder == currentFolder)

            if matches, let url = NSURL(string: "livecontainer-shortcut://execute?requestId=\(requestId)") {
                log("DarwinPoke", "匹配到待处理请求 requestId=\(requestId)")
                handler(url)
            }
        }
    }
    #endif
}

@available(iOS 16.0, *)
enum ShortcutBridgeValueSerializer {
    static func unwrapOptional(_ value: Any) -> Any? {
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional else { return value }
        guard let first = mirror.children.first else { return nil }
        return unwrapOptional(first.value)
    }

    static func extractDialogString(_ dialog: Any) -> String? {
        func readDeferredString(_ candidate: Any) -> String? {
            if let str = candidate as? String, !str.isEmpty { return str }
            if let nsStr = candidate as? NSString, nsStr.length > 0 { return nsStr as String }
            let obj = candidate as AnyObject
            let locSel = NSSelectorFromString("localizedStringForLocaleIdentifier:")
            if obj.responds(to: locSel),
               let text = obj.perform(locSel, with: Locale.current.identifier)?.takeUnretainedValue() as? String,
               !text.isEmpty {
                return text
            }
            let keySel = NSSelectorFromString("key")
            if obj.responds(to: keySel),
               let keyText = obj.perform(keySel)?.takeUnretainedValue() as? String,
               !keyText.isEmpty {
                return keyText
            }
            return nil
        }

        for c1 in Mirror(reflecting: dialog).children where c1.label == "storage" {
            for c2 in Mirror(reflecting: c1.value).children {
                if let direct = readDeferredString(c2.value) { return direct }
                for c3 in Mirror(reflecting: c2.value).children {
                    if let unwrapped = unwrapOptional(c3.value),
                       let nested = readDeferredString(unwrapped) {
                        return nested
                    }
                }
            }
        }
        return nil
    }

    static func serializeToJSONObject(_ value: Any, depth: Int) -> Any {
        if depth > 6 { return NSNull() }
        guard let unwrapped = unwrapOptional(value) else { return NSNull() }

        if let str = unwrapped as? String { return str }
        if let attr = unwrapped as? AttributedString { return String(attr.characters) }
        if let nsAttr = unwrapped as? NSAttributedString { return nsAttr.string }
        if let num = unwrapped as? NSNumber { return num }
        if let url = unwrapped as? URL { return url.absoluteString }
        if let date = unwrapped as? Date { return ISO8601DateFormatter().string(from: date) }
        if let enumVal = unwrapped as? any AppEnum {
            return String(describing: enumVal)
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

        let mirror = Mirror(reflecting: unwrapped)
        if mirror.displayStyle == .collection || mirror.displayStyle == .set {
            return mirror.children.map { serializeToJSONObject($0.value, depth: depth + 1) }
        }
        if mirror.displayStyle == .dictionary {
            var dictResult: [String: Any] = [:]
            for entry in mirror.children {
                let kv = Array(Mirror(reflecting: entry.value).children)
                if kv.count == 2 {
                    dictResult["\(kv[0].value)"] = serializeToJSONObject(kv[1].value, depth: depth + 1)
                }
            }
            return dictResult
        }
        if let encodable = unwrapped as? any Encodable,
           let encoded = try? JSONEncoder().encode(AnyEncodableBox(base: encodable)),
           let jsonObj = try? JSONSerialization.jsonObject(with: encoded) {
            return jsonObj
        }
        if (mirror.displayStyle == .struct || mirror.displayStyle == .class), !mirror.children.isEmpty {
            var objDict: [String: Any] = [:]
            for child in mirror.children {
                if let label = child.label {
                    objDict[label] = serializeToJSONObject(child.value, depth: depth + 1)
                }
            }
            if !objDict.isEmpty { return objDict }
        }
        return "\(unwrapped)"
    }
}
