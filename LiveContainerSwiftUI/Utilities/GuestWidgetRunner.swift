import Foundation
import UIKit

/// Turns a `livecontainer://widget-run` deep link produced by the GuestWidget
/// extension into the same on-disk request the "Guest App 快捷指令" action would
/// create, and returns the launch URL that starts the guest app with that request.
///
/// The widget extension cannot execute guest App Intents itself, so it only
/// forwards the user's configuration; the host app performs the privileged part.
enum GuestWidgetRunner {
    private struct FieldEntry: Codable {
        let id: String
        let label: String
        let isRequired: Bool
        let kind: String
    }

    private struct ActionEntry: Codable {
        let id: String
        let name: String
        let intentIdentifier: String
        let bundlePath: String
        let mangledTypeName: String?
        let fullyQualifiedTypeName: String?
        let openAppWhenRun: Bool
        let hasDeclaredOutput: Bool
        let fields: [FieldEntry]
    }

    private struct AppEntry: Codable {
        let folder: String
        let name: String
        let scope: String
        let container: String?
        let bundleIdentifier: String
        let actions: [ActionEntry]
    }

    private struct Snapshot: Codable {
        let apps: [AppEntry]
    }

    private static let maxPayloadBytes = 32 * 1024 * 1024

    /// Returns the LiveContainer launch URL for the configured guest action, or
    /// nil when the configuration no longer matches an installed app.
    static func prepareLaunch(from url: URL) -> URL? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else { return nil }
        func value(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }
        guard let appID = value("app"), let actionID = value("action") else { return nil }

        guard let snapshot = loadSnapshot(),
              let app = snapshot.apps.first(where: { "\($0.scope):\($0.folder)" == appID }),
              let action = app.actions.first(where: { $0.id == actionID }),
              let containerName = app.container, !containerName.isEmpty,
              (containerName as NSString).lastPathComponent == containerName,
              containerName != ".", containerName != ".." else {
            NSLog("[GuestWidget] configuration no longer matches an installed app")
            return nil
        }

        let parameters = decodeParameters(value("params"))
        guard let containerPath = containerPath(for: app, containerName: containerName) else {
            NSLog("[GuestWidget] unable to resolve container for \(appID)")
            return nil
        }

        guard let groupPath = LCSharedUtils.appGroupPath() else { return nil }
        let bridgeRoot = groupPath.appendingPathComponent("LiveContainer/ShortcutBridge", isDirectory: true)
        let requestsDir = bridgeRoot.appendingPathComponent("requests", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: requestsDir, withIntermediateDirectories: true)) != nil else {
            return nil
        }

        let requestID = UUID().uuidString
        let requestURL = requestsDir.appendingPathComponent("\(requestID).json")
        let callbackString = "livecontainer-shortcut://execute?requestId=\(requestID)"
        guard let callbackData = callbackString.data(using: .utf8) else { return nil }
        let encodedCallback = callbackData.base64EncodedString()

        let request: [String: Any] = [
            "version": 2,
            "requestId": requestID,
            "appId": appID,
            "appName": app.name,
            "bundleIdentifier": app.bundleIdentifier,
            "bundleFolderName": app.folder,
            "appScope": app.scope,
            "containerPath": containerPath,
            "containerName": containerName,
            "requiresForeground": true,
            "expiresAt": Date().addingTimeInterval(120).timeIntervalSince1970,
            "actionId": action.id,
            "actionName": action.name,
            "bundlePath": action.bundlePath,
            "intentIdentifier": action.intentIdentifier,
            "mangledTypeName": action.mangledTypeName ?? "",
            "fullyQualifiedTypeName": action.fullyQualifiedTypeName ?? "",
            "openAppWhenRun": action.openAppWhenRun,
            "hasDeclaredOutput": action.hasDeclaredOutput,
            "parameters": parameters,
            "parameterTypes": [:],
            "createdAt": ISO8601DateFormatter().string(from: Date())
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: request, options: [.sortedKeys]),
              data.count <= maxPayloadBytes,
              (try? data.write(to: requestURL, options: [.atomic])) != nil else {
            return nil
        }

        var launchComponents = URLComponents()
        launchComponents.scheme = "livecontainer"
        launchComponents.host = "livecontainer-launch"
        launchComponents.queryItems = [
            URLQueryItem(name: "bundle-name", value: app.folder),
            URLQueryItem(name: "bundle-scope", value: app.scope),
            URLQueryItem(name: "container-folder-name", value: containerName),
            URLQueryItem(name: "open-url", value: encodedCallback)
        ]
        return launchComponents.url
    }

    private static func loadSnapshot() -> Snapshot? {
        guard let groupPath = LCSharedUtils.appGroupPath() else { return nil }
        let url = groupPath.appendingPathComponent("LiveContainer/GuestWidgetApps.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Snapshot.self, from: data)
    }

    private static func decodeParameters(_ encoded: String?) -> [String: Any] {
        guard let encoded, !encoded.isEmpty, let data = Data(base64Encoded: encoded),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        return object
    }

    private static func containerPath(for app: AppEntry, containerName: String) -> String? {
        let root: URL
        if app.scope == "shared" {
            guard let groupPath = LCSharedUtils.appGroupPath() else { return nil }
            root = groupPath
        } else {
            root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents")
        }
        let candidate = root
            .appendingPathComponent("Data/Application", isDirectory: true)
            .appendingPathComponent(containerName, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        return candidate.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
