import Foundation

private actor Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var ready = false
    func wait() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            ready = true
        }
    }
    func release() { continuation?.resume(); continuation = nil }
}

@main
struct GuestShortcutRequestFilesTests {
    static var passed = 0
    static var failed = 0
    static func expect(_ value: Bool, _ label: String) {
        if value { passed += 1 }
        else { failed += 1; fputs("FAIL: \(label)\n", stderr) }
    }

    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let requests = root.appendingPathComponent("requests")
        let responses = root.appendingPathComponent("responses")
        try fm.createDirectory(at: requests, withIntermediateDirectories: true)
        try fm.createDirectory(at: responses, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let payload = Data("{}".utf8)

        let success = GuestShortcutRequestFiles(requestsDirectory: requests, responsesDirectory: responses, requestID: "A1")
        let claim = requests.appendingPathComponent("A1.claim")
        let result = try await success.run(requestData: payload) {
            expect(fm.fileExists(atPath: success.requestURL.path), "request published during action")
            try payload.write(to: success.responseURL)
            try payload.write(to: success.binaryURL)
            try payload.write(to: claim)
            return "native result"
        }
        expect(result == "native result", "successful return preserved")
        expect(!fm.fileExists(atPath: success.requestURL.path), "success removes request")
        expect(!fm.fileExists(atPath: success.responseURL.path), "success removes response")
        expect(!fm.fileExists(atPath: success.binaryURL.path), "success removes binary response")
        expect(fm.fileExists(atPath: claim.path), "caller cleanup preserves consumer claim")

        enum TestError: Error { case launchFailed }
        let failure = GuestShortcutRequestFiles(requestsDirectory: requests, responsesDirectory: responses, requestID: "B2")
        do {
            let _: String = try await failure.run(requestData: payload) { throw TestError.launchFailed }
            expect(false, "launch error rethrown")
        } catch TestError.launchFailed { expect(true, "launch error rethrown") }
        expect(!fm.fileExists(atPath: failure.requestURL.path), "launch error removes pending request")

        let cancel = GuestShortcutRequestFiles(requestsDirectory: requests, responsesDirectory: responses, requestID: "C3")
        let gate = Gate()
        let task = Task { try await cancel.run(requestData: payload) { await gate.wait(); return "late result" } }
        while !(await gate.ready) { await Task.yield() }
        task.cancel()
        expect(!fm.fileExists(atPath: cancel.requestURL.path), "cancellation removes request before uncooperative operation returns")
        await gate.release()
        do { _ = try await task.value; expect(false, "cancelled operation cannot report late success") }
        catch is CancellationError { expect(true, "cancelled operation cannot report late success") }

        let preCancelled = GuestShortcutRequestFiles(requestsDirectory: requests, responsesDirectory: responses, requestID: "D4")
        let preGate = Gate()
        let preTask = Task {
            await preGate.wait()
            return try await preCancelled.run(requestData: payload) { true }
        }
        while !(await preGate.ready) { await Task.yield() }
        preTask.cancel()
        await preGate.release()
        do { _ = try await preTask.value; expect(false, "already cancelled task cannot publish or execute") }
        catch is CancellationError { expect(true, "already cancelled task cannot publish or execute") }
        expect(!fm.fileExists(atPath: preCancelled.requestURL.path), "already cancelled request never remains pending")

        print("GuestShortcutRequestFilesTests: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
