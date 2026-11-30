import Foundation

/// Owns the caller's pending request and response files. Claim tombstones belong
/// to consumers and deliberately outlive this scope to prevent duplicate work.
final class GuestShortcutRequestFiles: @unchecked Sendable {
    let requestURL: URL
    let responseURL: URL
    let binaryURL: URL
    private let lock = NSLock()
    private var finished = false

    init(requestsDirectory: URL, responsesDirectory: URL, requestID: String) {
        requestURL = requestsDirectory.appendingPathComponent("\(requestID).json")
        responseURL = responsesDirectory.appendingPathComponent("\(requestID).json")
        binaryURL = responsesDirectory.appendingPathComponent("\(requestID).bin")
    }

    func run<T>(requestData: Data, operation: () async throws -> T) async throws -> T {
        defer { finish() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try publish(requestData)
            try Task.checkCancellation()
            let result = try await operation()
            try Task.checkCancellation()
            return result
        } onCancel: {
            self.finish()
        }
    }

    private func publish(_ data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { throw CancellationError() }
        try data.write(to: requestURL, options: .atomic)
    }

    private func finish() {
        lock.lock()
        defer { lock.unlock() }
        finished = true
        for url in [requestURL, responseURL, binaryURL] {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
