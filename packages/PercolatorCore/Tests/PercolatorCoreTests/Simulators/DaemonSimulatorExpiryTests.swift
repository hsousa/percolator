import Foundation
import PercolatorClient
import PercolatorProtocol
import SlotsClient
import Testing
@testable import PercolatorCore

/// Production wiring (#1019): the daemon's sweep reads the injected xcslot store and `xcrun`, and asks the simulator
/// service about holds.
@Suite(.serialized, .timeLimit(.minutes(1))) struct DaemonSimulatorExpiryTests {
    private static let udid = "AAAAAAAA-0000-4000-8000-000000000001"

    @Test func anExpiredSimulatorIsKeptWhileHeldAndDeletedOnceReleased() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let xcrun = temp.url.appending(path: "fake-xcrun")
        let listing = #"{"devices":{"iOS":[{"udid":"\#(Self.udid)","state":"Shutdown","name":"n","isAvailable":true}]}}"#
        try FakeExecutable.install("#!/bin/sh\n[ \"$2\" = list ] && echo '\(listing)'\nexit 0\n", at: xcrun)
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let path = try StubClaude.path(in: temp.url)
        let environment = ["PATH": path, "HOME": temp.url.path, "XCSLOT_HOME": paths.xcslotHome.path,
                           "XCSLOT_XCRUN": xcrun.path]
        let worker = StubWorker()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { CoverageEnvironment.adding(to: environment) }, terminalShell: nil, registry: ProcessGroupRegistry(), xcslotBinary: try FixtureSlotStore.binary(),
            simctl: FakeSimctl(script: []), simWorkerFactory: { _ in worker }, simulatorStatePollInterval: .seconds(3600))
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        let session = try await client.addProjectWithRootSession(path: repo.path)?.session
        let device = SimulatorDeviceParams(sessionID: try #require(session), udid: Self.udid)
        _ = try await client.request(.simulatorAttach(device))
        let store = FixtureSlotStore(home: paths.xcslotHome)
        let old = Date(timeIntervalSinceNow: -15 * 86_400)
        try store.writeSims([.init(udid: Self.udid, worktree: repo.canonicalized.path, registeredAt: old, name: "ptr-p-w-iPhone", lastUsed: old)])

        await daemon.manager.sweepOwnerless()
        #expect(try store.simUDIDs() == [Self.udid])

        // Released, but a session tab still shows it.
        let tab = try await client.request(.simulatorOpenTab(SimulatorOpenTabParams(sessionID: device.sessionID, udid: Self.udid)))
        guard case .simulatorTab(let opened) = tab else { throw ClientError.unexpectedResponse }
        #expect(try await client.request(.simulatorDetach(device)) == .accepted)
        await daemon.manager.sweepOwnerless()
        #expect(try store.simUDIDs() == [Self.udid])

        _ = try await client.request(.layoutApply(LayoutApplyParams(sessionID: device.sessionID, ops: [.closeTab(.simulator(opened))])))
        await daemon.manager.sweepOwnerless()
        #expect(try store.simUDIDs().isEmpty)
        await client.close()
        await daemon.stop()
    }
}
