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
        let axAgrees = await axSettingsAgreesWithTheHost(client, first: capabilities)
        let axReason = await client.helloReasons()["axSettings"] ?? "none"
        #expect(axAgrees, "axSettings advertised: \(capabilities.contains("axSettings")), reason: \(axReason)")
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

    /// `axSettings` is advertised iff the host resolves the iphonesimulator SDK, as the worker resolves it: each of its
    /// `xcrun` queries has a 10 s limit (`SDKIdentity.queryTimeout`), which a loaded host's cold `xcrun` can pass while the
    /// test's own later, warm, unbounded query succeeds (#1162). The worker keeps such a failure as its reason and tries
    /// again at the next hello, so a host with the SDK gets one more hello after a failed resolution. Without the SDK the
    /// capability is never advertised, and its absence always carries a reason.
    private func axSettingsAgreesWithTheHost(_ client: SimWorkerClient, first: Set<String>) async -> Bool {
        let hostHasSDK = await Self.hostHasSimulatorSDK()
        guard !first.contains("axSettings") else { return hostHasSDK }
        guard let reason = await client.helloReasons()["axSettings"] else { return false }
        guard hostHasSDK else { return true }
        // A resolution failure: an `xcrun` query timed out ("/usr/bin/xcrun timed out") or failed ("iphonesimulator SDK …").
        guard reason.contains("xcrun") || reason.contains("iphonesimulator SDK") else { return false }
        await client.invalidateCapabilities()
        return (try? await client.capabilities().contains("axSettings")) == true
    }

    private static func hostHasSimulatorSDK() async -> Bool {
        // Off the cooperative pool, ended by the time limit (#461).
        guard let result = try? await TestProcess.run(URL(fileURLWithPath: "/usr/bin/xcrun"), ["--sdk", "iphonesimulator", "--show-sdk-path"])
        else { return false }
        return result.status == 0 && result.text.hasPrefix("/")
    }
}
