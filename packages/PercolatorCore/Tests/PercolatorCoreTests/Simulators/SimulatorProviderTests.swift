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

    @Test func runnerTimesOut() async {
        let runner = shell(deadline: .milliseconds(50))
        await #expect(throws: SimctlError.timedOut) { _ = try await runner.run(["sleep 5"]) }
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
    }
}
