import Foundation
import PercolatorClient
import PercolatorProtocol
import SlotsClient
import Synchronization
import Testing
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `simctl` for ownership tests: a fixture catalog whose device list `create` appends to.
final class CatalogSimctl: SimctlRunning, Sendable {
    static let runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-0"
    static let created = "11111111-2222-4333-8444-555555555555"

    private struct State {
        var devices: [(udid: String, name: String)]
        var calls: [[String]] = []
        var createFails = false
        var quirk: Quirk?
        var states: [String: String] = [:]
    }

    /// Odd answers: a catalog without an iPhone, a create that prints nothing, a device the list never shows.
    enum Quirk { case noIPhone, silentCreate, unlisted }

    private let state: Mutex<State>

    func behave(_ quirk: Quirk) { state.withLock { $0.quirk = quirk } }

    init(_ devices: [(udid: String, name: String)] = []) { state = Mutex(State(devices: devices)) }

    var calls: [[String]] { state.withLock { $0.calls } }
    var creates: [[String]] { calls.filter { $0.first == "create" } }
    /// A device xcslot made (`FakeSimRegistry.onEnsure`): listed from now on unless `unlisted`.
    func add(_ udid: String, name: String) {
        state.withLock { state in
            guard state.quirk != .unlisted, !state.devices.contains(where: { $0.udid == udid }) else { return }
            state.devices.append((udid, name))
        }
    }
    func failCreates() { state.withLock { $0.createFails = true } }

    func run(_ arguments: [String]) async throws -> Data {
        try state.withLock { state in
            state.calls.append(arguments)
            let entries = state.devices.map {
                #"{"udid":"\#($0.udid)","name":"\#($0.name)","state":"\#(state.states[$0.udid] ?? "Shutdown")","isAvailable":true}"#
            }.joined(separator: ",")
            let devices = #""devices":{"\#(Self.runtime)":[\#(entries)]}"#
            switch arguments {
            case ["list", "devices", "-j"]:
                return Data("{\(devices)}".utf8)
            case ["list", "-j"]:
                let types = state.quirk == .noIPhone ? ["iPad Pro"] : ["iPhone 16", "iPhone 17", "iPad Pro"]
                let typeList = types.map { #"{"name":"\#($0)","identifier":"type.\#($0)"}"# }.joined(separator: ",")
                let supported = types.map { #"{"identifier":"type.\#($0)"}"# }.joined(separator: ",")
                let runtimes = #"{"identifier":"\#(Self.runtime)","name":"iOS 27.0","version":"27.0","platform":"iOS","isAvailable":true,"supportedDeviceTypes":[\#(supported)]}"#
                return Data("{\(devices),\"devicetypes\":[\(typeList)],\"runtimes\":[\(runtimes)]}".utf8)
            case let args where args.first == "create" && args.count == 4:
                if state.createFails { throw SimctlError.failed(status: 1, message: "disk full") }
                if state.quirk == .silentCreate { return Data() }
                // The first create answers `created`, later ones their own udid.
                let made = state.calls.filter { $0.first == "create" }.count
                let udid = made == 1 ? Self.created : "\(made)\(Self.created.dropFirst())"
                if state.quirk != .unlisted { state.devices.append((udid, args[1])) }
                return Data("\(udid)\n".utf8)
            case let args where args.count == 2 && args[0] == "boot":
                state.states[args[1]] = "Booted"
                return Data()
            case let args where args.count == 2 && args[0] == "erase":
                return Data()
            default:
                throw SimctlError.failed(status: 2, message: "unrouted")
            }
        }
    }
}

/// `simulator.list`'s ownership and `simulator.ensure` over a real daemon socket (#1017), xcslot's registry faked
/// (`FakeSimRegistry`, #1060; its naming and locks: `SimAPICLITests`).
@Suite(.timeLimit(.minutes(1))) struct SimulatorOwnershipTests {
    private static let mine = "AAAAAAAA-0000-4000-8000-000000000001"
    private static let theirs = "BBBBBBBB-0000-4000-8000-000000000002"
    private static let nobodys = "CCCCCCCC-0000-4000-8000-000000000003"

    private struct Rig {
        let temp: TempDir
        let daemon: Daemon
        let client: DaemonClient
        let socket: URL
        let sims: FakeSimRegistry
        let first: (session: Session, root: String)
        let second: (session: Session, root: String)

        func list(_ session: SessionID) async throws -> [SimulatorDevice] {
            guard case .simulators(let devices) = try await client.request(.simulatorList(SessionTarget(sessionID: session))) else {
                throw SetupFailed()
            }
            return devices
        }

        /// The requests of `simulator.list`/`ensure` (the daemon's own sweeps and import ask too).
        var asked: [SimRegistryRequest] {
            sims.requests.filter {
                switch $0 {
                case .ensurePrivate: true
                case .list(let inside, _, let registryOnly): registryOnly && inside != nil
                default: false
                }
            }
        }

        var ensureEnvironments: [[String: String]] {
            sims.state.withLock { state in
                zip(state.requests, state.environments).compactMap { if case .ensurePrivate = $0.0 { $0.1 } else { nil } }
            }
        }

        func ensure(_ session: SessionID, type: String? = nil) async throws -> Response {
            try await client.request(.simulatorEnsure(SimulatorEnsureParams(sessionID: session, type: type)))
        }
    }

    private struct SetupFailed: Error {}

    private static func run(
        _ simctl: CatalogSimctl, config: String? = nil, xcodes: FakeXcodeListing? = nil, _ body: (Rig) async throws -> Void
    ) async throws {
        let sims = FakeSimRegistry()
        // As xcslot: the type's private simulator of the label, created once, then reused.
        sims.update { state in
            state.onEnsure = { type, label, _ in
                let name = "ptr-dev-\(label)-\(type ?? "iPhone 17")"
                simctl.add(CatalogSimctl.created, name: name)
                return .success(SlotsSimEnsured(udid: CatalogSimctl.created, name: name, created: true))
            }
        }
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        if let config {
            try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
            try Data(config.utf8).write(to: paths.configFile)
        }
        // An inherited store the daemon must not use: its own is under its home (ADR 0030).
        let inherited = temp.url.appending(path: "slots", directoryHint: .isDirectory)
        var values = await StubClaude.environment()
        values["XCSLOT_HOME"] = inherited.path
        let environment = values
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { environment }, terminalShell: nil, registry: ProcessGroupRegistry(),
            xcodeListing: xcodes, simctl: simctl, simWorkerFactory: { _ in StubWorker() }, simulatorStatePollInterval: .seconds(3600), simulatorRegistry: sims)
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        do {
            var projects: [(session: Session, root: String)] = []
            for name in ["snout", "paw"] {
                let repo = try await GitFixture.makeRepository(in: temp.url, name: name)
                guard let id = try await client.addProjectWithRootSession(path: repo.path)?.session,
                      let session = await daemon.manager.store.session(id) else { throw SetupFailed() }
                projects.append((session, repo.canonicalized.path))
            }
            try await body(Rig(
                temp: temp, daemon: daemon, client: client, socket: paths.socket, sims: sims,
                first: projects[0], second: projects[1]))
        } catch {
            await client.close()
            await daemon.stop()
            throw error
        }
        await client.close()
        await daemon.stop()
    }

    private static func fixture() -> CatalogSimctl {
        CatalogSimctl([(mine, "a"), (theirs, "b"), (nobodys, "c")])
    }

    private static func owned(_ devices: [SimulatorDevice]) -> [String] {
        devices.filter { $0.ownedBySession == true }.map(\.udid).sorted()
    }

    @Test func theListMarksOnlyTheSessionCheckoutsSimulators() async throws {
        try await Self.run(Self.fixture()) { rig in
            rig.sims.update {
                $0.sims = [FakeSimRegistry.sim(Self.mine, worktree: rig.first.root), FakeSimRegistry.sim(Self.theirs, worktree: rig.second.root)]
            }
            let first = try await rig.list(rig.first.session.id)
            #expect(first.count == 3)
            #expect(Self.owned(first) == [Self.mine])
            #expect(Self.owned(try await rig.list(rig.second.session.id)) == [Self.theirs])
            #expect(rig.asked.first == .list(inside: rig.first.root, registryOnly: true), "the registry alone: no simctl")
        }
    }

    /// #1319: the picker names every registered device's checkout and project, not only the asking session's.
    @Test func theListNamesEveryRegisteredDevicesCheckoutAndProject() async throws {
        try await Self.run(Self.fixture()) { rig in
            rig.sims.update {
                $0.sims = [FakeSimRegistry.sim(Self.mine, worktree: rig.first.root), FakeSimRegistry.sim(Self.theirs, worktree: rig.second.root)]
            }
            let devices = try await rig.list(rig.first.session.id)
            func owner(_ udid: String) -> [String?] {
                let device = devices.first { $0.udid == udid }
                return [device?.checkout, device?.project]
            }
            #expect(owner(Self.mine) == [URL(fileURLWithPath: rig.first.root).lastPathComponent, "snout"])
            #expect(owner(Self.theirs) == [URL(fileURLWithPath: rig.second.root).lastPathComponent, "paw"])
            #expect(owner(Self.nobodys) == [nil, nil], "an unregistered device names nothing")
        }
    }

    @Test func aCheckoutWithoutASessionStillNamesItsDirectory() async throws {
        try await Self.run(Self.fixture()) { rig in
            rig.sims.update { $0.sims = [FakeSimRegistry.sim(Self.theirs, worktree: "/elsewhere/ptr-09")] }
            let device = try await rig.list(rig.first.session.id).first { $0.udid == Self.theirs }
            #expect(device?.checkout == "ptr-09" && device?.project == nil && device?.ownedBySession == nil)
        }
    }

    @Test func aNestedCheckoutsSimulatorIsNotTheEnclosingSessions() async throws {
        try await Self.run(Self.fixture()) { rig in
            rig.sims.update { $0.sims = [FakeSimRegistry.sim(Self.mine, worktree: rig.first.root + "/nested")] }
            let devices = try await rig.list(rig.first.session.id)
            #expect(Self.owned(devices).isEmpty)
        }
    }

    @Test func anUnreadableRegistryMarksNothing() async throws {
        try await Self.run(Self.fixture()) { rig in
            rig.sims.update {
                $0.sims = [FakeSimRegistry.sim(Self.mine, worktree: rig.first.root)]
                $0.unavailable = true
            }
            let devices = try await rig.list(rig.first.session.id)
            #expect(devices.count == 3)
            #expect(devices.allSatisfy { $0.ownedBySession == nil })
        }
    }

    @Test func ensureAsksXcslotForTheCheckoutsPrivateSimulatorAndMarksItOwned() async throws {
        let simctl = CatalogSimctl()
        try await Self.run(simctl) { rig in
            let first = try await rig.ensure(rig.first.session.id)
            guard case .simulatorDevice(let device) = first else { Issue.record("ensure: \(first)"); return }
            #expect(device.udid == CatalogSimctl.created)
            #expect(device.name == "ptr-dev-snout-iPhone 17")
            #expect(device.ownedBySession == true)
            #expect(rig.asked.first == .ensurePrivate(type: nil, label: "snout", worktree: rig.first.root))
            #expect(rig.ensureEnvironments.first == ["XCSLOT_SIM_ENSURE_WAIT": "30"], "30 s for both names")
            #expect(simctl.creates.isEmpty, "xcslot creates it, not the daemon")
            #expect(Self.owned(try await rig.list(rig.first.session.id)) == [device.udid])
            let second = try await rig.list(rig.second.session.id)
            #expect(Self.owned(second).isEmpty)
        }
    }

    /// #1065: the sim is for the Xcode the session's builds get (its or its project's choice, #1066), not the daemon's.
    @Test func ensureRunsUnderTheSessionsXcode() async throws {
        let xcodes = FakeXcodeListing([InstalledXcode(path: "/Applications/Xcode-26.4.app", version: "26.4", build: "26E100")])
        try await Self.run(CatalogSimctl(), xcodes: xcodes) { rig in
            _ = try await rig.ensure(rig.second.session.id)
            #expect(rig.ensureEnvironments.last == ["XCSLOT_SIM_ENSURE_WAIT": "30"], "no choice: xcslot's own rules")
            _ = try await rig.client.request(.sessionSetXcode(SessionXcodeParams(sessionID: rig.first.session.id, xcode: "26.4")))
            _ = try await rig.ensure(rig.first.session.id)
            #expect(rig.ensureEnvironments.last
                == ["XCSLOT_SIM_ENSURE_WAIT": "30", "DEVELOPER_DIR": "/Applications/Xcode-26.4.app/Contents/Developer"])
        }
    }

    @Test func ensurePassesANamedType() async throws {
        try await Self.run(CatalogSimctl()) { rig in
            guard case .simulatorDevice(let device) = try await rig.ensure(rig.second.session.id, type: "iPad Pro") else {
                Issue.record("ensure"); return
            }
            #expect(device.name == "ptr-dev-paw-iPad Pro")
            #expect(rig.asked.first == .ensurePrivate(type: "iPad Pro", label: "paw", worktree: rig.second.root))
        }
    }

    @Test(arguments: [
        (SlotsSimError(code: .failed, message: "no simulator device type named 'Nokia'"), "no simulator device type named 'Nokia'"),
        (SlotsSimError(code: .gaveUp, message: "gave up after 30s waiting for another 'sim ensure' of n"),
         "gave up after 30s waiting for another 'sim ensure' of n"),
        (SlotsSimError(code: .ownedElsewhere, message: "pick another name", udid: "U", owner: "/o"),
         "simulator U belongs to /o; pass the udid of another simulator (simulator_list)"),
        (SlotsSimError(code: SlotsSimError.Code(rawValue: "later"), message: "something new"), "something new"),
    ])
    func xcslotsRefusalIsTheAnswer(_ refusal: SlotsSimError, _ message: String) async throws {
        try await Self.run(CatalogSimctl()) { rig in
            rig.sims.update {
                $0.onEnsure = nil
                $0.ensureReply = .failure(refusal)
            }
            guard case .failure(let error) = try await rig.ensure(rig.first.session.id) else { Issue.record("accepted"); return }
            #expect(error == ProtocolError(code: .simulatorUnavailable, message: message))
        }
    }

    @Test func anXcslotThatCannotRunIsUnavailable() async throws {
        try await Self.run(CatalogSimctl()) { rig in
            rig.sims.update { $0.unavailable = true }
            guard case .failure(let error) = try await rig.ensure(rig.first.session.id) else { Issue.record("accepted"); return }
            #expect(error == ProtocolError(code: .simulatorUnavailable, message: "xcslot couldn't be run"))
        }
    }

    @Test func aSimulatorSimctlDoesNotListIsRefused() async throws {
        let simctl = CatalogSimctl()
        simctl.behave(.unlisted)
        try await Self.run(simctl) { rig in
            guard case .failure(let error) = try await rig.ensure(rig.first.session.id) else { Issue.record("accepted"); return }
            #expect(error == ProtocolError(code: .simulatorUnavailable, message: "simctl doesn't list the simulator \(CatalogSimctl.created)"))
        }
    }

    @Test func ensureWithIsolationOffIsRefused() async throws {
        try await Self.run(CatalogSimctl(), config: #"{"version": 1, "xcslot": {"simIsolation": false}}"#) { rig in
            guard case .failure(let error) = try await rig.ensure(rig.first.session.id) else { Issue.record("accepted"); return }
            #expect(error.code == .invalidRequest)
            #expect(error.message == "simulator isolation is off")
            #expect(rig.asked.isEmpty)
        }
    }

    @Test func ensureForAnUnknownSessionIsNotFound() async throws {
        try await Self.run(CatalogSimctl()) { rig in
            let nobody = SessionID(host: rig.first.session.id.host, local: "nobody")
            guard case .failure(let error) = try await rig.ensure(nobody) else { Issue.record("accepted"); return }
            #expect(error.code == .notFound)
            #expect(rig.asked.isEmpty)
        }
    }

    /// A cancelled caller never cancels xcslot (it registers what it creates).
    @Test func aCancelledEnsureLetsXcslotFinish() async throws {
        let sims = FakeSimRegistry()
        let started = AsyncStream.makeStream(of: Void.self)
        let finish = AsyncStream.makeStream(of: Void.self)
        let slow = SlowRegistry(base: sims, started: started.continuation, finish: finish.stream)
        sims.update { $0.ensureReply = .success(SlotsSimEnsured(udid: "U", name: "n", created: true)) }
        let ownership = SimulatorOwnership(registry: slow, isolationEnabled: { true })
        let task = Task { try await ownership.ensure(type: nil, checkout: .init(worktree: "/w", label: "a")) }
        for await _ in started.stream { break }
        task.cancel()
        finish.continuation.finish()
        #expect(try await task.value == "U")
        #expect(sims.requests == [.ensurePrivate(type: nil, label: "a", worktree: "/w")])
    }

    @Test func aToolEnsuresOnlyForItsOwnSessionAndReadsIsolation() async throws {
        let simctl = CatalogSimctl()
        try await Self.run(simctl) { rig in
            let agent = try #require(rig.first.session.agents.first?.id)
            let token = await rig.daemon.toolTokens.mint(scope: ToolScope(sessionID: rig.first.session.id, agentID: agent))
            let socket = rig.socket
            let (tool, welcome) = try await DaemonClient.connect(socketPath: socket, clientKind: .tool, token: token)
            #expect(welcome.snapshot.hostSettings?.xcslotSimIsolation == true)
            #expect(welcome.snapshot.hostSettings?.name == nil && welcome.snapshot.hostSettings?.binaryPaths == nil)
            let denied = try await tool.request(.simulatorEnsure(SimulatorEnsureParams(sessionID: rig.second.session.id)))
            guard case .failure(let refusal) = denied else { Issue.record("allowed"); return }
            #expect(refusal.message.contains("not allowed for this tool"))
            #expect(rig.asked.isEmpty)
            await tool.close()

            let session = DaemonSession(sessionID: rig.first.session.id) {
                try await DaemonClient.connect(socketPath: socket, clientKind: .tool, token: token)
            }
            #expect(try await session.simulatorIsolation())
            let device = try await session.ensureSimulator(type: "iPad Pro")
            #expect(device.udid == CatalogSimctl.created)
            #expect(rig.asked.contains(.ensurePrivate(type: "iPad Pro", label: "snout", worktree: rig.first.root)), "#1104: the type reaches xcslot")
            #expect(try await session.openSimulator(udid: device.udid, newTab: false).device.state == .booted)
            // A change reaches the open tool connection.
            #expect(try await rig.client.request(
                .hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotSimIsolation, value: .bool(false)))) == .accepted)
            #expect(try await waitFor { try await session.simulatorIsolation() == false })
        }
    }

    /// #1286: a tool erases only a simulator its session's checkout owns; another session's or nobody's is denied before
    /// simctl hears of it.
    @Test func aToolErasesOnlyItsOwnSessionsSimulator() async throws {
        let simctl = Self.fixture()
        try await Self.run(simctl) { rig in
            rig.sims.update {
                $0.sims = [FakeSimRegistry.sim(Self.mine, worktree: rig.first.root), FakeSimRegistry.sim(Self.theirs, worktree: rig.second.root)]
            }
            let agent = try #require(rig.first.session.agents.first?.id)
            let token = await rig.daemon.toolTokens.mint(scope: ToolScope(sessionID: rig.first.session.id, agentID: agent))
            let (tool, _) = try await DaemonClient.connect(socketPath: rig.socket, clientKind: .tool, token: token)
            for udid in [Self.theirs, Self.nobodys] {
                let denied = try await tool.request(.simulatorErase(SimulatorDeviceParams(sessionID: rig.first.session.id, udid: udid)))
                guard case .failure(let refusal) = denied else { Issue.record("erased \(udid)"); continue }
                #expect(refusal.message.contains("not allowed for this tool"), "\(udid)")
            }
            await tool.close()
            #expect(!simctl.calls.contains { $0.first == "erase" })
            // Its own, shut down: `simulator_erase`'s path (detach, no shutdown needed, erase) reaches simctl.
            let socket = rig.socket
            let session = DaemonSession(sessionID: rig.first.session.id) {
                try await DaemonClient.connect(socketPath: socket, clientKind: .tool, token: token)
            }
            try await session.eraseSimulator(udid: Self.mine)
            #expect(simctl.calls.filter { $0.first == "erase" } == [["erase", Self.mine]])
            #expect(!simctl.calls.contains { $0.first == "shutdown" })
            // Ownership changed since the tool listed it: the refusal says the device was closed first.
            let refused = await #expect(throws: ToolError.self) { try await session.eraseSimulator(udid: Self.theirs) }
            #expect(refused?.message.hasSuffix("It was not erased but is now shut down; simulator_open boots it again.") == true)
            #expect(simctl.calls.filter { $0.first == "erase" }.count == 1)
        }
    }

    /// #1306: a handler with simulators but no pins refuses `simulator.keep`.
    @Test func aHandlerWithoutPinsCannotKeep() async throws {
        let fixture = try await ManagerFixture.make()
        defer { fixture.temp.remove() }
        let service = SimulatorService(
            simctl: CatalogSimctl(), workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher())
        let handler = RequestHandler(
            manager: fixture.manager, store: fixture.store, agents: fixture.agents, terminals: fixture.terminals,
            hostID: ManagerFixture.host, gate: .test, simulators: service)
        let session = try await fixture.rootSession(named: "mine")
        let response = await handler.handle(.simulatorKeep(SimulatorKeepParams(sessionID: session.id)))
        #expect(response == .failure(ProtocolError(code: .simulatorUnavailable, message: "Simulators aren't available")))
        await service.shutdownAll()
    }

    @Test func aHandlerWithoutOwnershipCannotEnsure() async throws {
        let fixture = try await ManagerFixture.make()
        defer { fixture.temp.remove() }
        let service = SimulatorService(
            simctl: CatalogSimctl(), workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher())
        let handler = RequestHandler(
            manager: fixture.manager, store: fixture.store, agents: fixture.agents, terminals: fixture.terminals,
            hostID: ManagerFixture.host, gate: .test, simulators: service)
        let session = try await fixture.rootSession(named: "mine")
        let response = await handler.handle(.simulatorEnsure(SimulatorEnsureParams(sessionID: session.id)))
        #expect(response == .failure(ProtocolError(code: .simulatorUnavailable, message: "Simulators aren't available")))
    }

    /// The tool's one 45 s boot wait covers the ensure before it (clients such as Codex give up at 60 s).
    @Test func theBootWaitShrinksByWhatTheEnsureTook() {
        #expect(DaemonSession.bootBudget(.seconds(45), spent: nil) == .seconds(45))
        #expect(DaemonSession.bootBudget(.seconds(45), spent: .seconds(20)) == .seconds(25))
        #expect(DaemonSession.bootBudget(.seconds(45), spent: .seconds(80)) == .zero)
    }
}

/// Holds each request until `finish` ends, telling `started` first; a cancelled caller doesn't end the wait.
private struct SlowRegistry: SimulatorRegistry {
    let base: FakeSimRegistry
    let started: AsyncStream<Void>.Continuation
    let finish: AsyncStream<Void>

    func run(_ request: SimRegistryRequest, environment extra: [String: String]) async -> Data? {
        started.yield()
        for await _ in finish {}
        return await base.run(request, environment: extra)
    }
}
