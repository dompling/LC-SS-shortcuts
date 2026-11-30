//
//  GuestAppLauncher.swift
//  LaunchAppExtension
//
//  Scope-aware launcher extracted from LaunchAppIntent so upstream's intent file stays untouched.
//

import Foundation
import UIKit

struct GuestShortcutLaunchError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum GuestAppLauncher {
    private static var bookmarkResolved = false
    private static var ext: NSExtension?

    private static func forEachInstalledLC(
        schemes: [String] = LCSharedUtils.lcUrlSchemes(),
        isFree: Bool,
        block: (String, inout Bool) -> Void
    ) {
        for scheme in schemes {
            guard let url = URL(string: "\(scheme)://"),
                  lsApplicationWorkspaceCanOpenURL(url) else {
                continue
            }
            if isFree && LCSharedUtils.isLCScheme(inUse: scheme) {
                continue
            }
            var shouldBreak = false
            block(scheme, &shouldBreak)
            if shouldBreak {
                break
            }
        }
    }

    private static func firstFreeInstalledLC(preferredScheme: String?) -> String? {
        var schemeToLaunch: String?
        var schemes = LCSharedUtils.lcUrlSchemes() ?? ["livecontainer"]
        if let preferredScheme {
            schemes.removeAll { $0 == preferredScheme }
            schemes.insert(preferredScheme, at: 0)
        }
        forEachInstalledLC(schemes: schemes, isFree: true) { scheme, stop in
            schemeToLaunch = scheme
            stop = true
        }
        return schemeToLaunch
    }

    private static func openURL(launchOptions: [String: Any]) async throws {
        var shareExt = Self.ext
        if shareExt == nil {
            do {
                let shareIdentifier = ((Bundle.main.bundleIdentifier! as NSString).deletingPathExtension as NSString)
                    .appendingPathExtension("ShareExtension")
                shareExt = try NSExtension(identifier: shareIdentifier)
                Self.ext = shareExt
            } catch {
                NSLog("Failed to start extension \(error)")
                throw GuestShortcutLaunchError("无法启动扩展：\(error)。此操作需要保留 LaunchAppExtension 和 ShareExtension。SideStore 安装时请选择保留扩展并使用主描述文件，Impactor 请选择仅注册主包。")
            }
        }
        let extensionItem = NSExtensionItem()
        extensionItem.userInfo = launchOptions
        await shareExt?.beginRequest(withInputItems: [extensionItem])
    }

    static func launch(url launchURL: URL) async throws {
        let normalizedLaunchScheme = launchURL.scheme?.lowercased()
        var isLiveContainerURL = normalizedLaunchScheme == "livecontainer"
        let preferredScheme = isLiveContainerURL
            ? nil
            : (normalizedLaunchScheme == "livecontainer1" ? "livecontainer" : normalizedLaunchScheme)

        if let preferredScheme, let schemes = LCSharedUtils.lcUnorderedUrlSchemes() {
            isLiveContainerURL = schemes.contains(preferredScheme)
        }

        if !isLiveContainerURL && normalizedLaunchScheme != "sidestore" {
            throw GuestShortcutLaunchError("链接不属于 LiveContainer。")
        }

        guard let appGroupId = LCSharedUtils.appGroupID(),
              let lcSharedDefaults = UserDefaults(suiteName: appGroupId) else {
            throw GuestShortcutLaunchError("无法访问共享应用组，请检查 LiveContainer 的签名和应用组配置。")
        }

        if normalizedLaunchScheme == "sidestore" {
            lcSharedDefaults.set("livecontainer", forKey: "LCLaunchExtensionScheme")
            lcSharedDefaults.set("builtinSideStore", forKey: "LCLaunchExtensionBundleID")
            lcSharedDefaults.removeObject(forKey: "LCLaunchExtensionBundleScope")
            lcSharedDefaults.removeObject(forKey: "LCLaunchExtensionContainerName")
            // Reason: Persist sidestore:// callback URL for cold launches read by LCBootstrap.m.
            lcSharedDefaults.set(launchURL.absoluteString, forKey: "LCLaunchExtensionLaunchURL")
            lcSharedDefaults.set(Date.now, forKey: "LCLaunchExtensionLaunchDate")
            try await openURL(launchOptions: ["url": launchURL])
            return
        }

        if launchURL.host != "livecontainer-launch" {
            throw GuestShortcutLaunchError("这不是 LiveContainer 启动链接。")
        }

        var bundleId: String?
        var containerName: String?
        var bundleScope: String?
        var urlToOpen: String?
        var forceJIT = false
        guard var components = URLComponents(url: launchURL, resolvingAgainstBaseURL: false) else {
            throw GuestShortcutLaunchError("无法解析启动链接。")
        }

        for queryItem in components.queryItems ?? [] {
            if queryItem.name == "bundle-name", let bundleId1 = queryItem.value {
                bundleId = bundleId1
            } else if queryItem.name == "bundle-scope", let scope = queryItem.value {
                guard scope == "private" || scope == "shared" else {
                    throw GuestShortcutLaunchError("启动链接中的应用存储位置无效。")
                }
                bundleScope = scope
            } else if queryItem.name == "container-folder-name", let containerName1 = queryItem.value {
                containerName = containerName1
            } else if queryItem.name == "jit", let forceJIT1 = queryItem.value {
                if forceJIT1 == "true" {
                    forceJIT = true
                } else if forceJIT1 == "false" {
                    forceJIT = false
                }
            } else if queryItem.name == "open-url",
                      let b64URL = queryItem.value,
                      let urlData = Data(base64Encoded: b64URL),
                      let decodedURL = String(data: urlData, encoding: .utf8) {
                urlToOpen = decodedURL
            }
        }
        if let urlToOpen {
            guard urlToOpen.count <= 16_384, let openURL = URL(string: urlToOpen) else {
                throw GuestShortcutLaunchError("启动链接中的应用网址无效。")
            }
            // Reason: these schemes can read local files or execute script in the guest.
            let blockedSchemes: Set<String> = ["file", "javascript", "data", "vbscript", "about"]
            if let scheme = openURL.scheme?.lowercased(), blockedSchemes.contains(scheme) {
                throw GuestShortcutLaunchError("启动链接中的应用网址不受支持。")
            }
        }
        guard let bundleId else {
            throw GuestShortcutLaunchError("启动链接缺少应用标识。")
        }
        // Reason: bundle and container names are joined into paths downstream;
        // reject anything that is not a single path component.
        guard bundleId == (bundleId as NSString).lastPathComponent,
              bundleId != ".", bundleId != ".." else {
            throw GuestShortcutLaunchError("启动链接中的应用标识无效。")
        }
        if let containerName,
           containerName != (containerName as NSString).lastPathComponent
            || containerName == "." || containerName == ".." {
            throw GuestShortcutLaunchError("启动链接中的应用存储位置无效。")
        }

        if !Self.bookmarkResolved, let bookmarkData = lcSharedDefaults.data(forKey: "LCLaunchExtensionPrivateDocBookmark") {
            var isStale = false
            do {
                let url = try URL(resolvingBookmarkData: bookmarkData, bookmarkDataIsStale: &isStale)
                if url.startAccessingSecurityScopedResource() {
                    setenv("LC_HOME_PATH", (url.deletingLastPathComponent().path as NSString).utf8String, 1)
                } else {
                    lcSharedDefaults.set(nil, forKey: "LCLaunchExtensionPrivateDocBookmark")
                }
            } catch {
                lcSharedDefaults.set(nil, forKey: "LCLaunchExtensionPrivateDocBookmark")
            }
            Self.bookmarkResolved = true
        }

        var isSharedApp = false
        let appBundle = LCSharedUtils.findBundle(withBundleId: bundleId, scope: bundleScope, isSharedAppOut: &isSharedApp)
        guard let appBundle else {
            if bundleScope != nil { throw GuestShortcutLaunchError("在指定存储位置找不到所选应用，请重新选择。") }
            try await openURL(launchOptions: ["url": launchURL])
            return
        }

        guard let appInfoURL = appBundle.url(forResource: "LCAppInfo", withExtension: "plist") else {
            throw GuestShortcutLaunchError("找不到应用信息。")
        }

        let rawInfo = try PropertyListSerialization.propertyList(from: try Data(contentsOf: appInfoURL), format: nil)
        guard let appInfo = rawInfo as? [String: Any] else {
            throw GuestShortcutLaunchError("无法读取应用信息。")
        }
        let isHidden = appInfo["isHidden"] as? Bool ?? false
        let isLocked = appInfo["isLocked"] as? Bool ?? false
        let isJITNeeded = appInfo["isJITNeeded"] as? Bool ?? false

        if containerName == nil {
            containerName = appInfo["LCDataUUID"] as? String
        }

        var schemeToLaunch: String?
        var newLaunch = false
        var allowClassicMode = false
        if var runningScheme = LCSharedUtils.getContainerUsingLCScheme(withFolderName: containerName) {
            if runningScheme.hasSuffix("liveprocess") {
                runningScheme = (runningScheme as NSString).deletingPathExtension
            }
            schemeToLaunch = runningScheme
            allowClassicMode = true
        } else {
            newLaunch = true
            if isSharedApp {
                schemeToLaunch = firstFreeInstalledLC(preferredScheme: preferredScheme)
                allowClassicMode = schemeToLaunch != nil
            } else {
                schemeToLaunch = "livecontainer"
                allowClassicMode = !LCSharedUtils.isLCScheme(inUse: "livecontainer")
            }
        }

        guard let schemeToLaunch else {
            try await openURL(launchOptions: ["url": launchURL])
            return
        }

        if newLaunch && !forceJIT && !isHidden && !isLocked && !isJITNeeded {
            lcSharedDefaults.set(schemeToLaunch, forKey: "LCLaunchExtensionScheme")
            lcSharedDefaults.set(bundleId, forKey: "LCLaunchExtensionBundleID")
            lcSharedDefaults.set(bundleScope, forKey: "LCLaunchExtensionBundleScope")
            lcSharedDefaults.set(containerName, forKey: "LCLaunchExtensionContainerName")
            lcSharedDefaults.set(urlToOpen, forKey: "LCLaunchExtensionLaunchURL")
            lcSharedDefaults.set(Date.now, forKey: "LCLaunchExtensionLaunchDate")
        }

        components.scheme = schemeToLaunch
        guard let newURL = components.url else {
            throw GuestShortcutLaunchError("无法生成启动链接。")
        }

        var launchOptions: [String: Any] = ["url": newURL]
        if allowClassicMode {
            let cachedClassicMode = (appInfo["classicMode"] as? Bool ?? false)
                ? ((appInfo["LCClassicModeCache"] as? [String: Any])?["defaultClassicMode"] as? NSNumber)?.uintValue ?? 0
                : 0
            launchOptions["classicMode"] = cachedClassicMode
        }
        try await openURL(launchOptions: launchOptions)
    }
}
