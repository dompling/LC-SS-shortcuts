import Foundation

enum GuestShortcutLogger {
    private static let maxLogBytes = 512 * 1024
    private static let lock = NSLock()

    static func log(_ stage: String, _ message: String) {
        lock.lock()
        defer { lock.unlock() }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let line = "[\(formatter.string(from: Date()))] [Extension/\(stage)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        withLogDirectories { dir in
            appendLogData(data, to: dir.appendingPathComponent("shortcuts.log"))
        }
    }

    static func writeSnapshot(_ payload: [String: Any]) {
        lock.lock()
        defer { lock.unlock() }

        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return
        }
        withLogDirectories { dir in
            try? data.write(to: dir.appendingPathComponent("latest_execution.json"), options: [.atomic])
        }
    }

    private static func withLogDirectories(_ body: (URL) -> Void) {
        let fm = FileManager.default
        let groupID = LCSharedUtils.appGroupID()

        if let groupID, let groupURL = fm.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
            let groupLogDir = groupURL.appendingPathComponent("LiveContainer/ShortcutLogs", isDirectory: true)
            try? fm.createDirectory(at: groupLogDir, withIntermediateDirectories: true)
            body(groupLogDir)
        }

        if let groupID, let defaults = UserDefaults(suiteName: groupID) {
            // Reason: try each bookmark so a stale first entry does not hide logs.
            let candidates = ["LCShortcutLogDocBookmark", "LCLaunchExtensionPrivateDocBookmark"]
                .compactMap { defaults.data(forKey: $0) }
            for bookmark in candidates {
                var stale = false
                if let docsURL = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale),
                   docsURL.startAccessingSecurityScopedResource() {
                    defer { docsURL.stopAccessingSecurityScopedResource() }
                    let docLogDir = docsURL.appendingPathComponent("ShortcutLogs", isDirectory: true)
                    try? fm.createDirectory(at: docLogDir, withIntermediateDirectories: true)
                    body(docLogDir)
                    break
                }
            }
        }
    }

    private static func appendLogData(_ data: Data, to fileURL: URL) {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? Int,
           size > maxLogBytes,
           let existing = try? Data(contentsOf: fileURL) {
            let trimmed = existing.suffix(maxLogBytes / 2)
            try? trimmed.write(to: fileURL, options: [.atomic])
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
}
