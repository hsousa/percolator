import Foundation
import PercolatorClient
import PercolatorProtocol
import SlotsClient
import Testing
@testable import PercolatorCore

private struct BootedB2Simctl: SimctlRunning {
    func run(_ arguments: [String]) async throws -> Data {
        guard arguments == ["list", "devices", "-j"] else { return Data() }
        let entry = #"{"udid":"B2","name":"ptr-p-b2","state":"Booted","isAvailable":true}"#
        return Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(entry)]}}"#.utf8)
    }
}

/// Muting through a real daemon (#1612): the checkout's layers decide, the person's request turns the sound on, a daemon
/// without audio refuses. Its own loop never runs here (`trackBootedSimulators` off): the test drives the reads.
@Suite(.timeLimit(.minutes(1))) struct DaemonSimulatorMuteTests {
    private struct Rig {
        let daemon: Daemon
        let registry: FakeSimRegistry
        let client: DaemonClient
        let session: SessionID
        let repo: URL
        let paths: PercolatorPaths

        func setSound(_ on: Bool, udid: String = "B2") async throws -> Response {
            try await client.request(.simulatorSetSound(SimulatorSoundParams(sessionID: session, udid: udid, on: on)))
        }
    }

    private func run(audio: FakeSimulatorAudio?, _ body: (Rig) async throws -> Void) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let registry = FakeSimRegistry()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            xcslotBinary: nil, simctl: BootedB2Simctl(), simWorkerFactory: { _ in StubWorker() },
            simulatorIDValidator: SimulatorProvider.validateLoose, simulatorStatePollInterval: .seconds(3600),
            simulatorRegistry: registry, simulatorAudio: audio)
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        do {
            let session = try #require(try await client.addProjectWithRootSession(path: repo.path)?.session)
            let stored = try #require(await daemon.manager.store.session(session))
            let project = try #require(await daemon.manager.store.project(stored.projectID))
            let checkout = CheckoutEnvironment.checkout(session: stored, project: project).worktree
            registry.update { $0.sims = [
                FakeSimRegistry.sim("B2", worktree: checkout, name: "ptr-p-b2", state: "Booted", leased: true, leaseID: "1-1"),
                FakeSimRegistry.sim("C3", worktree: "/elsewhere", name: "ptr-q", state: "Booted", leased: true, leaseID: "2-2"),
            ] }
            try await body(Rig(daemon: daemon, registry: registry, client: client, session: session, repo: repo, paths: paths))
        } catch {
            await client.close()
            await daemon.stop()
            throw error
        }
        await client.close()
        await daemon.stop()
    }

    @Test func theCheckoutsLayersDecideOverTheMacs() async throws {
        try await run(audio: FakeSimulatorAudio()) { rig in
            let muter = try #require(rig.daemon.simulatorMuter)
            func write(_ value: Bool, to url: URL) throws {
                try Data(#"{"simulators": {"muteDuringTests": \#(value)}}"#.utf8).write(to: url)
            }
            await muter.readLeases()
            #expect(await muter.sounds() == ["B2": .muted, "C3": .muted])
            try write(false, to: rig.paths.configFile)
            await muter.readLeases()
            #expect(await muter.sounds().isEmpty)
            try write(true, to: rig.repo.appending(path: ".percolator.json"))
            await muter.readLeases()
            #expect(await muter.sounds() == ["B2": .muted], "a checkout of no project follows the Mac")
            try write(false, to: rig.repo.appending(path: ".percolator.local.json"))
            await muter.readLeases()
            #expect(await muter.sounds().isEmpty)
        }
    }

    @Test func thePersonTurnsTheSoundOnAndADeviceNoRunHoldsIsRefused() async throws {
        try await run(audio: FakeSimulatorAudio()) { rig in
            let muter = try #require(rig.daemon.simulatorMuter)
            guard case .failure(let early) = try await rig.setSound(true) else { Issue.record("accepted without a run"); return }
            #expect(early.code == .invalidRequest)
            await muter.readLeases()
            #expect(try await rig.setSound(true) == .accepted)
            #expect(await muter.sounds()["B2"] == .on)
            #expect(try await rig.setSound(false) == .accepted)
            #expect(await muter.sounds()["B2"] == .muted)
        }
    }

    @Test func aDaemonWithoutAudioRefuses() async throws {
        try await run(audio: nil) { rig in
            #expect(rig.daemon.simulatorMuter == nil)
            guard case .failure(let error) = try await rig.setSound(true) else { Issue.record("accepted"); return }
            #expect(error.code == .simulatorUnavailable)
        }
    }
}
