import Foundation
import PercolatorClient
import PercolatorProtocol
import SlotsClient
import Testing
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// One booted device ("B2"), whatever else is asked.
private struct BootedB2Simctl: SimctlRunning {
    func run(_ arguments: [String]) async throws -> Data {
        guard arguments == ["list", "devices", "-j"] else { return Data() }
        let entry = #"{"udid":"B2","name":"ptr-p-b2","state":"Booted","isAvailable":true}"#
        return Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(entry)]}}"#.utf8)
    }
}

/// `simulator.services` through a real daemon (#1322, ADR 0045): a tool keeps a service for its checkout (written to the
/// shared file, pushed to the private simulator's registry entry), the config watcher and `simulator.ensure` push too,
/// `simulator.list` shows the off-list, and another session's checkout is out of reach.
@Suite(.timeLimit(.minutes(1))) struct DaemonSimulatorServicesTests {
    private struct Rig {
        let daemon: Daemon
        let registry: FakeSimRegistry
        let client: DaemonClient
        let session: SessionID
        let agent: AgentID
        let socket: URL
        let repo: URL
        let checkout: String

        func tools() async -> DaemonSession {
            let token = await daemon.toolTokens.mint(scope: ToolScope(sessionID: session, agentID: agent))
            let socket = socket
            return DaemonSession(sessionID: session) {
                try await DaemonClient.connect(socketPath: socket, clientKind: .tool, token: token)
            }
        }

        var b2: SlotsSimList.Sim? { registry.sims.first { $0.udid == "B2" } }
    }

    private func run(_ body: (Rig) async throws -> Void) async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let registry = FakeSimRegistry()
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            xcslotBinary: nil, simctl: BootedB2Simctl(), simWorkerFactory: { _ in StubWorker() },
            simulatorIDValidator: SimulatorProvider.validateLoose, simulatorStatePollInterval: .seconds(3600),
            simulatorRegistry: registry)
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        do {
            let session = try #require(try await client.addProjectWithRootSession(path: repo.path)?.session)
            let stored = try #require(await daemon.manager.store.session(session))
            let project = try #require(await daemon.manager.store.project(stored.projectID))
            let checkout = CheckoutEnvironment.checkout(session: stored, project: project).worktree
            // B2: the checkout's private simulator, booted, on the built-in set.
            registry.update { state in
                state.sims = [FakeSimRegistry.sim("B2", worktree: checkout, name: "ptr-p-b2", state: "Booted", servicesOff: SlotsSimServices.defaultOff)]
            }
            let agent = try #require(stored.agents.first?.id)
            try await body(Rig(
                daemon: daemon, registry: registry, client: client, session: session, agent: agent, socket: paths.socket, repo: repo,
                checkout: checkout))
        } catch {
            await client.close()
            await daemon.stop()
            throw error
        }
        await client.close()
        await daemon.stop()
    }

    @Test func aToolKeepsICloudForItsCheckoutAndRemovingItTurnsItOffAgain() async throws {
        try await run { rig in
            let tools = await rig.tools()
            let kept = try await tools.simulatorServices(set: ["icloud": true], unset: [], requires: [])
            // Written to the shared file, as a merge-friendly map.
            let file = rig.repo.appending(path: ".percolator.json")
            let text = try String(contentsOf: file, encoding: .utf8)
            #expect(text.contains(#""icloud": true"#), "\(text)")
            #expect(kept.written.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() } == file.resolvingSymlinksInPath())
            #expect(kept.changed == ["icloud", "icloud.cloudkit", "icloud.drive", "icloud.keychain"])
            let icloud = try #require(kept.services.first { $0.id == "icloud" })
            #expect(icloud.running && icloud.source == .shared)
            // Pushed to the registry entry; booted and only turned on, so started now without a reboot (#1363).
            #expect(rig.b2?.servicesOff?.contains("icloud") == false)
            let device = try #require(kept.devices.first)
            #expect(kept.devices.count == 1 && device.udid == "B2" && device.booted && !device.rebootPending)
            #expect(device.started?.contains("com.apple.cloudd") == true && device.startsAtNextBoot == [])
            #expect(await !rig.daemon.simulatorServices.reboots.isPending("B2"))
            // `simulator.list` shows the session's device with its off-list.
            guard case .simulators(let devices) = try await rig.client.request(.simulatorList(SessionTarget(sessionID: rig.session))) else {
                Issue.record("no simulator list")
                return
            }
            let listed = try #require(devices.first { $0.udid == "B2" })
            #expect(listed.ownedBySession == true)
            #expect(listed.servicesOff == rig.b2?.servicesOff)

            let back = try await tools.simulatorServices(set: [:], unset: ["icloud"], requires: [])
            #expect(back.changed == ["icloud", "icloud.cloudkit", "icloud.drive", "icloud.keychain"])
            #expect(rig.b2?.servicesOff == SlotsSimServices.defaultOff)
            // Turned off again: never stopped live, it reboots once free.
            #expect(back.devices.first?.rebootPending == true)
            #expect(await rig.daemon.simulatorServices.reboots.isPending("B2"))
            // A plain read writes nothing.
            let read = try await tools.simulatorServices(set: [:], unset: [], requires: [])
            #expect(read.written == nil && read.changed.isEmpty)
        }
    }

    @Test func badIdsAreRefusedAndNothingIsWritten() async throws {
        try await run { rig in
            let file = rig.repo.appending(path: ".percolator.json")
            for params in [
                SimulatorServicesParams(sessionID: rig.session, set: ["icloud.typo": true]),
                SimulatorServicesParams(sessionID: rig.session, unset: ["nope"]),
                SimulatorServicesParams(sessionID: rig.session, set: ["icloud": true], unset: ["icloud"]),
                // #1365: an unknown feature refuses the whole request, the write included.
                SimulatorServicesParams(sessionID: rig.session, set: ["icloud": true], requires: ["push", "telepathy"]),
                SimulatorServicesParams(sessionID: rig.session, requires: ["connectivity.push"]),
            ] {
                guard case .failure(let error) = try await rig.client.request(.simulatorServices(params)) else {
                    Issue.record("accepted \(params)")
                    continue
                }
                #expect(error.code == .invalidRequest)
                if params.requires != nil {
                    #expect(error.message.contains("isn't an app feature") && error.message.contains("universal-links"), "\(error.message)")
                }
            }
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    /// #1365: `requires` checks app features against the checkout's set: yes, or no plus the ids to keep; the answer
    /// reflects a write in the same request; without it every known feature is listed.
    @Test func requiredFeaturesSayWhatToKeep() async throws {
        try await run { rig in
            func ask(_ params: SimulatorServicesParams) async throws -> SimulatorServicesState {
                guard case .simulatorServices(let state) = try await rig.client.request(.simulatorServices(params)) else {
                    throw ProtocolError(code: .internalError, message: "no services answer")
                }
                return state
            }
            func summary(_ state: SimulatorServicesState) -> [String] {
                (state.features ?? []).map { "\($0.id) \($0.supported) \($0.keep.joined(separator: ","))" }
            }
            let read = try await ask(SimulatorServicesParams(sessionID: rig.session, requires: ["push", "storekit", "universal-links", "push"]))
            #expect(summary(read) == ["push false connectivity.push", "storekit true ", "universal-links true "])
            #expect(read.features?.first?.name == SlotsSimServices.feature("push")?.name)
            #expect(read.written == nil)

            let kept = try await ask(SimulatorServicesParams(sessionID: rig.session, set: ["connectivity.push": true], requires: ["push"]))
            #expect(summary(kept) == ["push true "])
            #expect(kept.written != nil)

            let all = try await ask(SimulatorServicesParams(sessionID: rig.session))
            #expect(all.features?.map(\.id) == SlotsSimServices.featureIDs)
            #expect(all.features?.first { $0.id == "cloudkit" }?.keep == ["icloud.cloudkit"])
        }
    }

    @Test func aNonGitProjectHasNoSharedFileToWrite() async throws {
        try await run { rig in
            let temp = try TempDir()
            defer { temp.remove() }
            let plain = temp.url.appending(path: "plain", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
            let session = try #require(try await rig.client.addProjectWithRootSession(path: plain.path)?.session)
            let answer = try await rig.client.request(.simulatorServices(SimulatorServicesParams(sessionID: session, set: ["icloud": true])))
            guard case .failure(let refused) = answer else {
                Issue.record("wrote a shared file outside git")
                return
            }
            #expect(refused.code == .invalidRequest && refused.message.contains("isn't a git repository"), "\(refused.message)")
            #expect(!FileManager.default.fileExists(atPath: plain.appending(path: ".percolator.json").path))
        }
    }

    @Test func aToolReachesOnlyItsOwnSessionsCheckout() async throws {
        try await run { rig in
            let temp = try TempDir()
            defer { temp.remove() }
            let otherRepo = try await GitFixture.makeRepository(in: temp.url, name: "other")
            let other = try #require(try await rig.client.addProjectWithRootSession(path: otherRepo.path)?.session)
            let token = await rig.daemon.toolTokens.mint(scope: ToolScope(sessionID: rig.session, agentID: rig.agent))
            let tool = try await DaemonClient.connect(socketPath: rig.socket, clientKind: .tool, token: token).0
            let answer = try await tool.request(.simulatorServices(SimulatorServicesParams(sessionID: other, set: ["icloud": true])))
            await tool.close()
            guard case .failure(let refused) = answer else {
                Issue.record("a tool changed another session's simulators")
                return
            }
            #expect(refused.message.contains("not allowed for this tool"), "\(refused.message)")
            #expect(!FileManager.default.fileExists(atPath: otherRepo.appending(path: ".percolator.json").path))
        }
    }

    @Test func aConfigChangePushesToTheProjectsSimulators() async throws {
        try await run { rig in
            try #"{"simulators": {"services": {"siri": true}}}"#.write(
                to: rig.repo.appending(path: ".percolator.json"), atomically: true, encoding: .utf8)
            // What the watcher calls on the change (real FSEvents can drop one under a loaded run, #563).
            let project = try #require(await rig.daemon.manager.store.session(rig.session)?.projectID)
            await rig.daemon.manager.configFilesChanged(project)
            #expect(await waitFor { rig.b2?.servicesOff?.contains("siri") == false })
        }
    }

    /// The global layer (Settings writes it through `host.setSetting`) reaches every checkout's simulators.
    @Test func aHostSettingEditPushesTheGlobalLayer() async throws {
        try await run { rig in
            let global = await rig.daemon.manager.configs.loader.paths.configFile
            try #"{"simulators": {"services": {"photos": true}}}"#.write(to: global, atomically: true, encoding: .utf8)
            let edit = Request.hostSetSetting(HostSettingParams(key: HostSettingKey.browserPublicSites, value: .unset))
            #expect(try await rig.client.request(edit) == .accepted)
            #expect(await waitFor { rig.b2?.servicesOff?.contains("photos") == false })
        }
    }

    /// A worktree session's checkout reads its own files; the periodic look pushes them to its simulator.
    @Test func aWorktreeSessionsSimulatorGetsItsOwnCheckoutsSet() async throws {
        try await run { rig in
            let project = try #require(await rig.daemon.manager.store.session(rig.session)?.projectID)
            let created = try await rig.daemon.manager.createSession(
                SessionCreateParams(projectID: project, name: "wt", workspace: .newWorktree(branch: nil, baseRef: nil))).session
            let stored = try #require(await rig.daemon.manager.store.session(created.id))
            let owner = try #require(await rig.daemon.manager.store.project(project))
            let worktree = CheckoutEnvironment.checkout(session: stored, project: owner).worktree
            try #"{"simulators": {"services": {"siri": true}}}"#.write(
                to: URL(fileURLWithPath: worktree).appending(path: ".percolator.local.json"), atomically: true, encoding: .utf8)
            rig.registry.update { state in
                state.sims.append(FakeSimRegistry.sim("W1", worktree: worktree, name: "ptr-p-w1", state: "Shutdown", servicesOff: SlotsSimServices.defaultOff))
            }
            await rig.daemon.simulatorServices.syncAll()
            let w1 = rig.registry.sims.first { $0.udid == "W1" }
            #expect(w1?.servicesOff?.contains("siri") == false)
            // The root checkout's file has no such key: its simulator keeps the built-in set.
            #expect(rig.b2?.servicesOff == SlotsSimServices.defaultOff)
        }
    }

    @Test func ensureSetsTheCheckoutsServicesBeforeAnythingBootsIt() async throws {
        try await run { rig in
            try #"{"simulators": {"services": {"health": true}}}"#.write(
                to: rig.repo.appending(path: ".percolator.local.json"), atomically: true, encoding: .utf8)
            rig.registry.update { $0.ensureReply = .success(SlotsSimEnsured(udid: "B2", name: "ptr-p-b2", created: false)) }
            guard case .simulatorDevice(let device) = try await rig.client.request(
                .simulatorEnsure(SimulatorEnsureParams(sessionID: rig.session, type: nil))) else {
                Issue.record("no ensured device")
                return
            }
            #expect(rig.b2?.servicesOff?.contains("health") == false)
            #expect(device.servicesOff == rig.b2?.servicesOff)
        }
    }

    /// `project.simulatorServices` (#1323, Settings): the project root's checkout, overrides in its shared file, each row's
    /// global and shared values beside the one in force; reset removes the key.
    @Test func settingsOverrideTheProjectRootsSharedFileOverTheHostDefault() async throws {
        try await run { rig in
            let project = try #require(await rig.daemon.manager.store.session(rig.session)?.projectID)
            let global = await rig.daemon.manager.configs.loader.paths.configFile
            try #"{"simulators": {"services": {"icloud": false}}}"#.write(to: global, atomically: true, encoding: .utf8)
            let request = { (set: [String: Bool]?, unset: [String]?) async throws -> SimulatorServicesState in
                let params = ProjectSimulatorServicesParams(projectID: project, set: set, unset: unset)
                guard case .simulatorServices(let state) = try await rig.client.request(.projectSimulatorServices(params)) else {
                    throw ProtocolError(code: .internalError, message: "no services")
                }
                return state
            }
            let read = try await request(nil, nil)
            let inherited = try #require(read.services.first { $0.id == "icloud" })
            #expect(!inherited.running && inherited.source == .global && inherited.global == false && inherited.shared == nil)
            #expect(read.written == nil)

            let kept = try await request(["icloud": true], nil)
            let file = rig.repo.appending(path: ".percolator.json")
            #expect(try String(contentsOf: file, encoding: .utf8).contains(#""icloud": true"#))
            let icloud = try #require(kept.services.first { $0.id == "icloud" })
            #expect(icloud.running && icloud.source == .shared && icloud.global == false && icloud.shared == true)
            #expect(kept.devices.map(\.udid) == ["B2"])
            #expect(rig.b2?.servicesOff?.contains("icloud") == false)

            let reset = try await request(nil, ["icloud"])
            let back = try #require(reset.services.first { $0.id == "icloud" })
            #expect(!back.running && back.source == .global && back.shared == nil)
            #expect(try !String(contentsOf: file, encoding: .utf8).contains("icloud"))
        }
    }

    @Test func projectServicesRefuseAnUnknownProjectBadIdsAndTools() async throws {
        try await run { rig in
            let project = try #require(await rig.daemon.manager.store.session(rig.session)?.projectID)
            let missing = ProjectID(host: project.host, local: "missing")
            guard case .failure(let notFound) = try await rig.client.request(
                .projectSimulatorServices(ProjectSimulatorServicesParams(projectID: missing))) else {
                Issue.record("answered an unknown project")
                return
            }
            #expect(notFound.code == .notFound)
            guard case .failure(let bad) = try await rig.client.request(
                .projectSimulatorServices(ProjectSimulatorServicesParams(projectID: project, set: ["nope": true]))) else {
                Issue.record("accepted an unknown id")
                return
            }
            #expect(bad.code == .invalidRequest)
            let token = await rig.daemon.toolTokens.mint(scope: ToolScope(sessionID: rig.session, agentID: rig.agent))
            let tool = try await DaemonClient.connect(socketPath: rig.socket, clientKind: .tool, token: token).0
            let answer = try await tool.request(.projectSimulatorServices(ProjectSimulatorServicesParams(projectID: project, set: ["icloud": true])))
            await tool.close()
            guard case .failure(let denied) = answer else {
                Issue.record("a tool wrote project settings")
                return
            }
            #expect(denied.message.contains("not allowed for this tool"), "\(denied.message)")
            #expect(!FileManager.default.fileExists(atPath: rig.repo.appending(path: ".percolator.json").path))
        }
    }
}
