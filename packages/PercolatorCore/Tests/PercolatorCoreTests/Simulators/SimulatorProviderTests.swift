import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SimulatorProviderTests {
    static let listJSON = """
    {"devices":{
      "com.apple.CoreSimulator.SimRuntime.iOS-27-0":[
        {"udid":"A1","name":"iPhone 18 Pro","state":"Booted","isAvailable":true},
        {"udid":"B2","name":"iPhone 17","state":"Shutdown","isAvailable":true},
        {"udid":"C3","name":"Broken","state":"Shutdown","isAvailable":false}],
      "com.apple.CoreSimulator.SimRuntime.watchOS-27-0":[
        {"udid":"W1","name":"Watch","state":"Shutdown","isAvailable":true}]}}
    """

    @Test func listsAvailableIOSDevicesWithRuntimeNames() async throws {
        let simctl = FakeSimctl(responses: [Data(Self.listJSON.utf8)])
        let devices = try await SimulatorProvider(simctl: simctl, validator: SimulatorProvider.validateLoose).devices()
        #expect(devices.map(\.udid) == ["A1", "B2"])
        #expect(devices[0].runtime == "iOS 27.0")
        #expect(devices[0].state == .booted)
        #expect(simctl.calls == [["list", "devices", "-j"]])
    }

    @Test func bootAndShutdownCallSimctl() async throws {
        let simctl = FakeSimctl(responses: [Data(), Data()])
        let provider = SimulatorProvider(simctl: simctl, validator: SimulatorProvider.validateLoose)
        try await provider.boot(udid: "B2")
        try await provider.shutdown(udid: "A1")
        #expect(simctl.calls == [["boot", "B2"], ["shutdown", "A1"]])
    }

    @Test func bootingAnAlreadyBootedDeviceIsNotAnError() async throws {
        let simctl = FakeSimctl(failures: [SimctlError.failed(status: 164, message: "Unable to boot device in current state: Booted")])
        try await SimulatorProvider(simctl: simctl, validator: SimulatorProvider.validateLoose).boot(udid: "A1")
    }

    @Test func rejectsUDIDsThatAreNotUUIDs() async {
        let provider = SimulatorProvider(simctl: FakeSimctl(responses: []), validator: SimulatorProvider.validateLoose)
        await #expect(throws: ProtocolError.self) { try await provider.boot(udid: "--help") }
    }

    @Test(arguments: ["A1 B2", "A1;B2", "", "-A1", "G1", "A\n1", String(repeating: "A", count: 37)])
    func rejectsMalformedUDIDs(udid: String) async {
        let simctl = FakeSimctl(responses: [])
        let provider = SimulatorProvider(simctl: simctl, validator: SimulatorProvider.validateLoose)
        await #expect(throws: ProtocolError.self) { try await provider.shutdown(udid: udid) }
        #expect(simctl.calls.isEmpty)
    }

    @Test func productionValidatorRejectsShortIDsAndAcceptsUUIDs() async throws {
        let simctl = FakeSimctl(responses: [])
        let provider = SimulatorProvider(simctl: simctl)
        await #expect(throws: ProtocolError.self) { try await provider.boot(udid: "A1") }
        #expect(simctl.calls.isEmpty)
        try await SimulatorProvider(simctl: FakeSimctl(responses: [Data()])).boot(udid: "3F2504E0-4F89-11D3-9A0C-0305E82C3301")
    }

    @Test func devicesSortHasUdidTiebreak() async throws {
        let json = """
        {"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[
          {"udid":"D4","name":"iPhone","state":"Booted","isAvailable":true},
          {"udid":"B2","name":"iPhone","state":"Booted","isAvailable":true}]}}
        """
        let devices = try await SimulatorProvider(simctl: FakeSimctl(responses: [Data(json.utf8)])).devices()
        #expect(devices.map(\.udid) == ["B2", "D4"])
    }

    @Test func acceptsCanonicalUUID() throws {
        try SimulatorProvider.validateUUID("3F2504E0-4F89-11D3-9A0C-0305E82C3301")
    }

    private func shell(deadline: Duration = .seconds(30)) -> ProcessSimctlRunner {
        ProcessSimctlRunner(deadline: deadline, executable: URL(filePath: "/bin/sh"), prefixArguments: ["-c"])
    }

    @Test func runnerCapturesOutputAndReportsFailure() async throws {
        let data = try await shell().run(["printf abc"])
        #expect(data == Data("abc".utf8))
        do {
            _ = try await shell().run(["echo boom >&2; exit 3"])
            Issue.record("expected a throw")
        } catch SimctlError.failed(let status, let message) {
            #expect(status == 3)
            #expect(message.contains("boom"))
        }
    }

    @Test func runnerTimesOut() async throws {
        let clock = ManualClock()
        var runner = shell(deadline: .seconds(30))
        runner.clock = clock
        let run = Task { [runner] in try await runner.run(["exec sleep 300"]) }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(30))
        await #expect(throws: SimctlError.timedOut) { _ = try await untilCancelled(run) }
    }

    @Test func runnerReportsAMissingExecutable() async {
        let runner = ProcessSimctlRunner(executable: URL(filePath: "/nonexistent/xcrun"))
        await #expect(throws: SimctlError.xcrunMissing) { _ = try await runner.run(["list"]) }
    }

    /// stderr is capped too (the failure message), while the child still drains it to the end.
    @Test func runnerCapsTheFailureMessage() async {
        do {
            _ = try await shell().run(["yes e | head -c 100000 >&2; exit 4"])
            Issue.record("expected a throw")
        } catch SimctlError.failed(let status, let message) {
            #expect(status == 4)
            #expect(message.utf8.count == ProcessSimctlRunner.errorLimit)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func runnerThrowsWhenOutputExceedsTheCap() async {
        let runner = ProcessSimctlRunner(deadline: .seconds(30), outputLimit: 1000, executable: URL(filePath: "/bin/sh"),
                                         prefixArguments: ["-c"])
        await #expect(throws: SimctlError.outputTooLarge) { _ = try await runner.run(["yes | head -c 100000"]) }
    }

    @Test func runnerReturnsOutputWithinTheCap() async throws {
        let runner = ProcessSimctlRunner(deadline: .seconds(30), outputLimit: 1000, executable: URL(filePath: "/bin/sh"),
                                         prefixArguments: ["-c"])
        let data = try await runner.run(["printf abc"])
        #expect(data == Data("abc".utf8))
        // Exactly the cap is not over it.
        #expect(try await runner.run(["yes | head -c 1000"]).count == 1000)
    }

    /// Output arriving in many reads (larger than one 64 KiB chunk, faster than the reader) is returned whole.
    @Test func runnerReturnsMultiChunkOutput() async throws {
        let data = try await shell().run(["yes | head -c 300000"])
        #expect(data.count == 300_000)
        #expect(data.prefix(4) == Data("y\ny\n".utf8))
    }

    /// Cancelling the caller kills the child and throws `CancellationError` instead of waiting out the run.
    @Test func runnerCancellationKillsTheChild() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let pidFile = temp.url.appending(path: "pid").path
        let run = Task { try await shell(deadline: TestTiming.beyondTheTimeLimit).run(["echo $$ > '\(pidFile)'; exec sleep 300"]) }
        #expect(await waitFor { (try? String(contentsOfFile: pidFile, encoding: .utf8))?.hasSuffix("\n") == true })
        let pid = try #require(pid_t(String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .newlines)))
        run.cancel()
        await #expect(throws: CancellationError.self) { _ = try await untilCancelled(run) }
        #expect(kill(pid, 0) == -1, "the run returns only once its child is gone")
    }

    /// The cancel's SIGTERM ends the output (its only holder, a background `sleep`, dies; the drain finishes at once) but the
    /// child ignores it and lives on until the SIGKILL after the grace: the run returns only once it is reaped, not when its
    /// pipes close. Holds under any load, unlike the test above, whose drain and exit arrive together. A cancelled exit wait
    /// that ended at once failed that one only under load (#619, #610).
    @Test func runnerCancelledReturnsOnlyOnceTheChildOutlivingItsOutputIsReaped() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let pidFile = temp.url.appending(path: "pid").path
        let script = "sleep 300 & trap '' TERM; exec >/dev/null 2>&1; echo $$ > '\(pidFile)'; while :; do sleep 1; done"
        let run = Task { try await shell(deadline: TestTiming.beyondTheTimeLimit).run([script]) }
        #expect(await waitFor { (try? String(contentsOfFile: pidFile, encoding: .utf8))?.hasSuffix("\n") == true })
        let pid = try #require(pid_t(String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .newlines)))
        run.cancel()
        await #expect(throws: CancellationError.self) { _ = try await untilCancelled(run) }
        #expect(kill(pid, 0) == -1, "the run returns only once its child is gone")
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    /// The child's pipes are closed (drained) before the cancel and it ignores SIGTERM: the run still kills it (SIGKILL
    /// after the grace) and returns only once it is reaped. A cancelled exit wait used to end at once, leaving it
    /// running or a zombie (#610).
    @Test func runnerCancelledAfterTheOutputClosedStillKillsAndReapsTheChild() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let pidFile = temp.url.appending(path: "pid").path
        let script = "trap '' TERM; exec >/dev/null 2>&1; echo $$ > '\(pidFile)'; while :; do sleep 1; done"
        let run = Task { try await shell(deadline: TestTiming.beyondTheTimeLimit).run([script]) }
        #expect(await waitFor { (try? String(contentsOfFile: pidFile, encoding: .utf8))?.hasSuffix("\n") == true })
        let pid = try #require(pid_t(String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .newlines)))
        run.cancel()
        await #expect(throws: CancellationError.self) { _ = try await untilCancelled(run) }
        #expect(kill(pid, 0) == -1, "the run returns only once its child is gone")
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    /// A caller cancelled before the spawn never starts the command: a cancelled `erase` must not wipe the device.
    @Test func runnerCancelledBeforeStartNeverRunsTheCommand() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let marker = temp.url.appending(path: "ran").path
        let runner = shell(deadline: TestTiming.beyondTheTimeLimit)
        let run = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await runner.run(["touch '\(marker)'"])
        }
        await #expect(throws: CancellationError.self) { _ = try await untilCancelled(run) }
        #expect(!FileManager.default.fileExists(atPath: marker))
    }
}
