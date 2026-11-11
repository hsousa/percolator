import Foundation
import PercolatorSimWorkerKit
import Testing
@testable import PercolatorCore

/// The real `percolator-sim-worker`, built next to the test bundle by `swift test`, behind the real supervisor. No
/// simulator needed: `hello` and shutdown never touch one.
@Suite(.timeLimit(.minutes(1))) struct SimWorkerClientRealBinaryTests {
    @Test(.timeLimit(.minutes(1)))
    func helloAnswersThenStopIsClean() async throws {
        guard let executable = BundledExecutable.locate("percolator-sim-worker") else {
            try Test.cancel("percolator-sim-worker isn't built next to the test bundle")
        }
        // hello starts a real background helper compile: keep it out of the user's cache.
        let cache = FileManager.default.temporaryDirectory.appending(path: "sim-ax-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cache) }
        let client = SimWorkerClient(executable: executable, udid: UUID().uuidString,
                                     environment: [AXSettingsHelper.cacheOverrideVariable: cache.path])
        let reply = try await client.send(SimWorkerRequest(op: "hello", args: [:]))
        #expect(reply.ok)
        #expect(reply.result?.keys.contains("xcode") == true)
        // axSettings: advertised iff the host resolves the iphonesimulator SDK (the worker's first hello).
        // framebuffer: iff CoreSimulator loads and its display API resolves. rotation: CoreSimulator's device lookup
        // plus `SimDevice lookup:error:` (no display API); hid: that plus the libxpc simulator bridge; keyboard: = hid.
        // accessibility: CoreSimulator's device lookup plus AccessibilityPlatformTranslation's AXPTranslator.
        let capabilities = try await client.capabilities()
        #expect(capabilities.isSubset(of: ["accessibility", "axSettings", "framebuffer", "hid", "keyboard", "rotation"]))
        #expect(capabilities.contains("keyboard") == capabilities.contains("hid"))
        #expect(await capabilities.contains("axSettings") == Self.hostHasSimulatorSDK())
        let coreSimulator = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator"
        #expect(capabilities.contains("framebuffer") == FileManager.default.fileExists(atPath: coreSimulator))
        #expect(!capabilities.contains("rotation") || FileManager.default.fileExists(atPath: coreSimulator))
        #expect(!capabilities.contains("hid") || capabilities.contains("rotation"))
        #expect(!capabilities.contains("accessibility") || FileManager.default.fileExists(atPath: coreSimulator))
        // No device has this random udid: CoreSimulator is loaded and queried, nothing it prints reaches the replies.
        let frame = try await client.send(SimWorkerRequest(op: "frame", args: ["timeoutMs": "10000"]))
        #expect(!frame.ok)
        #expect(frame.message?.hasPrefix("framebuffer unavailable") == true, "unexpected frame reply: \(frame.message ?? "nil")")
        let unknown = try await client.send(SimWorkerRequest(op: "nope", args: [:]))
        #expect(!unknown.ok)
        #expect(unknown.message == "unknown op")
        #expect(await client.status == .running)
        await client.stop()
        #expect(await client.status == .stopped)
    }

    private static func hostHasSimulatorSDK() async -> Bool {
        // Off the cooperative pool, ended by the time limit (#461).
        guard let result = try? await TestProcess.run(URL(fileURLWithPath: "/usr/bin/xcrun"), ["--sdk", "iphonesimulator", "--show-sdk-path"])
        else { return false }
        return result.status == 0 && result.text.hasPrefix("/")
    }
}
