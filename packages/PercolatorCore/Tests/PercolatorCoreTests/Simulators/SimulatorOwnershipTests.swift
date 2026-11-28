import Foundation
import PercolatorClient
import PercolatorProtocol
import Slots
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
            default:
                throw SimctlError.failed(status: 2, message: "unrouted")
            }
        }
    }
}

/// `simulator.list`'s ownership and `simulator.ensure` over a real daemon socket (#1017).
@Suite(.timeLimit(.minutes(1))) struct SimulatorOwnershipTests {
    private static let mine = "AAAAAAAA-0000-4000-8000-000000000001"
    private static let theirs = "BBBBBBBB-0000-4000-8000-000000000002"
    private static let nobodys = "CCCCCCCC-0000-4000-8000-000000000003"

    private struct Rig {
        let temp: TempDir
        let daemon: Daemon
        let client: DaemonClient
        let socket: URL
        let sims: SimRegistry
        let first: (session: Session, root: String)
        let second: (session: Session, root: String)

        func list(_ session: SessionID) async throws -> [SimulatorDevice] {
            guard case .simulators(let devices) = try await client.request(.simulatorList(SessionTarget(sessionID: session))) else {
                throw SetupFailed()
            }
            return devices
        }

        func ensure(_ session: SessionID, type: String? = nil) async throws -> Response {
            try await client.request(.simulatorEnsure(SimulatorEnsureParams(sessionID: session, type: type)))
        }
    }

    private struct SetupFailed: Error {}

    private static func run(_ simctl: CatalogSimctl, config: String? = nil, _ body: (Rig) async throws -> Void) async throws {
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
            simctl: simctl, simWorkerFactory: { _ in StubWorker() }, simulatorStatePollInterval: .seconds(3600))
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
            let home = paths.xcslotHome.path
            let store = await SlotMonitor.resolveStore(environment: { ["XCSLOT_HOME": home] })
            try await body(Rig(
                temp: temp, daemon: daemon, client: client, socket: paths.socket, sims: store.sims,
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
            try rig.sims.register(udid: Self.mine, worktree: rig.first.root)
            try rig.sims.register(udid: Self.theirs, worktree: rig.second.root)
            let first = try await rig.list(rig.first.session.id)
            #expect(first.count == 3)
            #expect(Self.owned(first) == [Self.mine])
            #expect(Self.owned(try await rig.list(rig.second.session.id)) == [Self.theirs])
        }
    }

    @Test func anUnreadableRegistryMarksNothing() async throws {
        try await Self.run(Self.fixture()) { rig in
            try rig.sims.register(udid: Self.mine, worktree: rig.first.root)
            try Data("not json".utf8).write(to: rig.sims.root.appending(path: "sims.json"))
            let devices = try await rig.list(rig.first.session.id)
            #expect(devices.count == 3)
            #expect(devices.allSatisfy { $0.ownedBySession == nil })
        }
    }

    @Test func ensureCreatesTheDefaultTypeOnceThenReusesIt() async throws {
        let simctl = CatalogSimctl()
        try await Self.run(simctl) { rig in
            let first = try await rig.ensure(rig.first.session.id)
            guard case .simulatorDevice(let device) = first else { Issue.record("ensure: \(first)"); return }
            #expect(device.udid == CatalogSimctl.created)
            #expect(device.name == "ptr-dev-snout-iPhone 17")
            #expect(device.ownedBySession == true)
            #expect(simctl.creates == [["create", "ptr-dev-snout-iPhone 17", "type.iPhone 17", CatalogSimctl.runtime]])
            let entry = try #require(try rig.sims.entries().first)
            #expect(entry.worktree == rig.first.root && entry.name == "ptr-dev-snout-iPhone 17" && entry.lastUsed != nil)
            // Registered in the home's store, never the inherited one.
            #expect(!FileManager.default.fileExists(atPath: rig.temp.url.appending(path: "slots/v1/sims.json").path))
            guard case .simulatorDevice(let again) = try await rig.ensure(rig.first.session.id) else { Issue.record("reuse"); return }
            #expect(again.udid == device.udid)
            #expect(simctl.creates.count == 1)
            #expect(Self.owned(try await rig.list(rig.first.session.id)) == [device.udid])
            #expect(Self.owned(try await rig.list(rig.second.session.id)).isEmpty)
        }
    }

    @Test func ensureTakesANamedType() async throws {
        let simctl = CatalogSimctl()
        try await Self.run(simctl) { rig in
            guard case .simulatorDevice(let device) = try await rig.ensure(rig.second.session.id, type: "iPad Pro") else {
                Issue.record("ensure"); return
            }
            #expect(device.name == "ptr-dev-paw-iPad Pro")
        }
    }

    @Test(arguments: ["Nokia", "type.iPad Pro", ""])
    func ensureRefusesWhatIsNotADeviceTypeName(_ type: String) async throws {
        let simctl = CatalogSimctl()
        try await Self.run(simctl) { rig in
            guard case .failure(let error) = try await rig.ensure(rig.first.session.id, type: type) else { Issue.record("accepted"); return }
            #expect(error.code == .simulatorUnavailable)
            #expect(error.message == "no simulator device type named '\(type)'")
            #expect(simctl.creates.isEmpty)
        }
    }

    @Test func aFailedCreateAnswersItsMessageAndRegistersNothing() async throws {
        let simctl = CatalogSimctl()
        simctl.failCreates()
        try await Self.run(simctl) { rig in
            guard case .failure(let error) = try await rig.ensure(rig.first.session.id) else { Issue.record("accepted"); return }
            #expect(error.code == .simulatorUnavailable)
            #expect(error.message == "xcrun simctl create failed (disk full)")
            #expect(try rig.sims.entries().isEmpty)
        }
    }

    @Test func ensureWithIsolationOffIsRefused() async throws {
        let simctl = CatalogSimctl()
        try await Self.run(simctl, config: #"{"version": 1, "xcslot": {"simIsolation": false}}"#) { rig in
            guard case .failure(let error) = try await rig.ensure(rig.first.session.id) else { Issue.record("accepted"); return }
            #expect(error.code == .invalidRequest)
            #expect(error.message == "simulator isolation is off")
            #expect(simctl.creates.isEmpty)
        }
    }

    @Test func ensureForAnUnknownSessionIsNotFound() async throws {
        try await Self.run(CatalogSimctl()) { rig in
            let nobody = SessionID(host: rig.first.session.id.host, local: "nobody")
            guard case .failure(let error) = try await rig.ensure(nobody) else { Issue.record("accepted"); return }
            #expect(error.code == .notFound)
        }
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
            #expect(simctl.creates.isEmpty)
            await tool.close()

            let session = DaemonSession(sessionID: rig.first.session.id) {
                try await DaemonClient.connect(socketPath: socket, clientKind: .tool, token: token)
            }
            #expect(try await session.simulatorIsolation())
            let device = try await session.ensureSimulator()
            #expect(device.udid == CatalogSimctl.created)
            #expect(try await session.openSimulator(udid: device.udid).device.state == .booted)
            // A change reaches the open tool connection.
            #expect(try await rig.client.request(
                .hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotSimIsolation, value: .bool(false)))) == .accepted)
            #expect(try await waitFor { try await session.simulatorIsolation() == false })
        }
    }

    @Test(arguments: [
        (CatalogSimctl.Quirk.noIPhone, "no available iOS runtime supports an iPhone; install one (Xcode > Settings > Components)"),
        (.silentCreate, "xcrun simctl create failed (no UDID printed)"),
        (.unlisted, "simctl doesn't list the simulator \(CatalogSimctl.created)"),
    ])
    func anOddSimctlIsRefusedWithItsReason(_ quirk: CatalogSimctl.Quirk, _ message: String) async throws {
        let simctl = CatalogSimctl()
        simctl.behave(quirk)
        try await Self.run(simctl) { rig in
            guard case .failure(let error) = try await rig.ensure(rig.first.session.id) else { Issue.record("accepted"); return }
            #expect(error.code == .simulatorUnavailable)
            #expect(error.message == message)
        }
    }

    /// As `xcslot sim ensure`: a store that can't be written neither locks nor registers, and the simulator is still made.
    @Test func anUnwritableStoreStillCreatesTheSimulator() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "not-a-folder")
        try Data().write(to: file)
        let home = file.path
        let ownership = SimulatorOwnership(environment: { ["XCSLOT_HOME": home] }, isolationEnabled: { true })
        let simctl = CatalogSimctl()
        let udid = try await ownership.ensure(type: "iPhone 17", checkout: .init(worktree: temp.url.path, label: "a"), simctl: simctl)
        #expect(udid == CatalogSimctl.created)
        #expect(await ownership.udids(of: temp.url.path).isEmpty)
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

    @Test func aHeldNameLockGivesUpAfterThirtySeconds() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let clock = ManualClock()
        let path = temp.url.path
        let ownership = SimulatorOwnership(environment: { ["XCSLOT_HOME": path] }, isolationEnabled: { true }, clock: clock)
        let store = await SlotMonitor.resolveStore(environment: { ["XCSLOT_HOME": path] })
        let held = try #require(try store.sims.tryEnsureLock(name: "xcslot-a-iPhone 17"))
        defer { held.release() }
        let simctl = CatalogSimctl()
        let run = Task {
            try await ownership.ensure(type: "iPhone 17", checkout: .init(worktree: path, label: "a"), simctl: simctl)
        }
        for _ in 0..<150 {
            await clock.waitForSleepers(1)
            clock.advance(by: SimulatorOwnership.lockPoll)
        }
        let error = await #expect(throws: ProtocolError.self) { try await run.value }
        #expect(error?.code == .simulatorUnavailable)
        #expect(error?.message == "gave up after 30s waiting for another 'sim ensure' of xcslot-a-iPhone 17")
        #expect(simctl.calls.isEmpty)
    }

    @Test func aCheckoutThatIsNotADirectoryIsRefused() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let path = temp.url.path
        let ownership = SimulatorOwnership(environment: { ["XCSLOT_HOME": path] }, isolationEnabled: { true })
        let error = await #expect(throws: ProtocolError.self) {
            try await ownership.ensure(type: nil, checkout: .init(worktree: path + "/gone", label: "a"), simctl: CatalogSimctl())
        }
        #expect(error?.message == "worktree \(path)/gone is not a directory")
    }

    /// Same-named checkouts (#1028): each gets its own simulator, and keeps it once the other is gone.
    @Test func checkoutsWithOneLabelEachGetTheirOwnSimulator() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let path = temp.url.path
        let first = temp.url.appending(path: "one").path
        let second = temp.url.appending(path: "two").path
        for dir in [first, second] { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
        let ownership = SimulatorOwnership(environment: { ["XCSLOT_HOME": path] }, isolationEnabled: { true })
        let simctl = CatalogSimctl()
        func ensure(_ worktree: String) async throws -> String {
            try await ownership.ensure(type: "iPhone 17", checkout: .init(worktree: worktree, label: "a"), simctl: simctl)
        }
        let mine = try await ensure(first)
        let theirs = try await ensure(second)
        #expect(mine != theirs)
        let names = simctl.creates.map { $0[1] }
        #expect(names.first == "xcslot-a-iPhone 17")
        #expect(names.last?.wholeMatch(of: /xcslot-a-iPhone 17-[0-9a-f]{6}/) != nil, "\(names)")
        #expect(await ownership.udids(of: first) == [mine])
        #expect(await ownership.udids(of: second) == [theirs])
        try FileManager.default.removeItem(atPath: first)
        #expect(try await ensure(second) == theirs)
        #expect(simctl.creates.count == 2)
    }

    /// Reachable only through a hash collision: the suffixed name is another checkout's too.
    @Test func aSimulatorOfAnotherLiveCheckoutIsNotAdopted() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let path = temp.url.path
        let names = SimDestination.privateNames(prefix: "xcslot-", label: "a", name: "iPhone 17", worktree: path)
        let store = await SlotMonitor.resolveStore(environment: { ["XCSLOT_HOME": path] })
        try store.sims.register(udid: Self.theirs, worktree: "/")
        try store.sims.register(udid: Self.nobodys, worktree: "/")
        let ownership = SimulatorOwnership(environment: { ["XCSLOT_HOME": path] }, isolationEnabled: { true })
        let simctl = CatalogSimctl([(Self.theirs, names[0]), (Self.nobodys, names[1])])
        let error = await #expect(throws: ProtocolError.self) {
            try await ownership.ensure(type: "iPhone 17", checkout: .init(worktree: path, label: "a"), simctl: simctl)
        }
        #expect(error?.message == "simulator \(Self.nobodys) belongs to /; pass the udid of another simulator (simulator_list)")
        #expect(simctl.creates.isEmpty)
    }

    /// The daemon's expiry locks a simulator by its own name: an ensure holds the suffixed name's lock too.
    @Test func aHeldSuffixedNameLockIsWaitedForAsWell() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let clock = ManualClock()
        let path = temp.url.path
        let suffixed = SimDestination.privateNames(prefix: "xcslot-", label: "a", name: "iPhone 17", worktree: path)[1]
        let ownership = SimulatorOwnership(environment: { ["XCSLOT_HOME": path] }, isolationEnabled: { true }, clock: clock)
        let store = await SlotMonitor.resolveStore(environment: { ["XCSLOT_HOME": path] })
        let held = try #require(try store.sims.tryEnsureLock(name: suffixed))
        let simctl = CatalogSimctl()
        let run = Task {
            try await ownership.ensure(type: "iPhone 17", checkout: .init(worktree: path, label: "a"), simctl: simctl)
        }
        await clock.waitForSleepers(1)
        #expect(simctl.calls.isEmpty)
        held.release()
        clock.advance(by: SimulatorOwnership.lockPoll)
        #expect(try await run.value == CatalogSimctl.created)
    }

    /// Both locks share the one 30 s wait.
    @Test func theTwoNameLocksShareOneWait() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let clock = ManualClock()
        let path = temp.url.path
        let names = SimDestination.privateNames(prefix: "xcslot-", label: "a", name: "iPhone 17", worktree: path)
        let ownership = SimulatorOwnership(environment: { ["XCSLOT_HOME": path] }, isolationEnabled: { true }, clock: clock)
        let store = await SlotMonitor.resolveStore(environment: { ["XCSLOT_HOME": path] })
        let first = try #require(try store.sims.tryEnsureLock(name: names[0]))
        let second = try #require(try store.sims.tryEnsureLock(name: names[1]))
        defer { second.release() }
        let run = Task {
            try await ownership.ensure(type: "iPhone 17", checkout: .init(worktree: path, label: "a"), simctl: CatalogSimctl())
        }
        for tick in 0..<150 {
            await clock.waitForSleepers(1)
            if tick == 100 { first.release() }
            clock.advance(by: SimulatorOwnership.lockPoll)
        }
        let error = await #expect(throws: ProtocolError.self) { try await run.value }
        #expect(error?.message == "gave up after 30s waiting for another 'sim ensure' of \(names[1])")
    }
}
