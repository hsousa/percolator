import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// The simulator tools end to end (#291): `MCPServer` + `DaemonSession` over a real daemon socket with a fake simctl and
/// worker (the `DaemonSimulatorTests` setup), on a `.tool` connection scoped to the project's home session.
@Suite(.timeLimit(.minutes(1))) struct SimulatorToolsEndToEndTests {
    static let udid = "6A1C0E44-1D2B-4F7E-9C31-0123456789AB"
    static let other = "7B2D1F55-2E3C-4A8F-8D42-123456789ABC"

    /// simctl with a device list it keeps up to date: `boot` books the device (as `Booting` for `bootingLists` lists
    /// first), `shutdown` shuts it down; anything else (`ui …` read-backs) fails, which the daemon tolerates.
    final class DeviceSimctl: SimctlRunning, Sendable {
        private struct State {
            var states: [String: String]
            var booting = 0
            var calls: [[String]] = []
        }
        private let state: Mutex<State>
        let bootingLists: Int
        /// The state `boot` leaves the device in ("Booting" = stuck booting, "Shutdown" = the boot fell through).
        let bootLeaves: String

        init(_ states: [String: String], bootingLists: Int = 0, bootLeaves: String = "Booted") {
            state = Mutex(State(states: states))
            self.bootingLists = bootingLists
            self.bootLeaves = bootLeaves
        }

        var calls: [[String]] { state.withLock { $0.calls } }
        var boots: Int { calls.filter { $0.first == "boot" }.count }
        func set(_ udid: String, _ value: String) { state.withLock { $0.states[udid] = value } }

        func run(_ arguments: [String]) async throws -> Data {
            try state.withLock { state in
                state.calls.append(arguments)
                switch arguments {
                case ["list", "devices", "-j"]:
                    let devices = state.states.sorted { $0.key < $1.key }.map { udid, value in
                        var shown = value
                        if value == "Booted", state.booting > 0 {
                            state.booting -= 1
                            shown = "Booting"
                        }
                        return #"{"udid":"\#(udid)","name":"iPhone \#(udid.prefix(2))","state":"\#(shown)","isAvailable":true}"#
                    }
                    return Data(#"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(devices.joined(separator: ","))]}}"#.utf8)
                case let args where args.count == 2 && args[0] == "boot":
                    state.states[args[1]] = bootLeaves
                    state.booting = bootingLists
                    return Data()
                case let args where args.count == 2 && args[0] == "shutdown":
                    state.states[args[1]] = "Shutdown"
                    return Data()
                default:
                    throw SimctlError.failed(status: 1, message: "unrouted")
                }
            }
        }
    }

    struct Rig {
        let temp: TempDir
        let daemon: Daemon
        let session: SessionID
        let agent: AgentID
        let socket: URL
        let worker: StubWorker
        let simctl: DeviceSimctl

        func token() async -> String {
            await daemon.toolTokens.mint(scope: ToolScope(sessionID: session, agentID: agent))
        }

        func context(bootWait: Duration = TestTiming.beyondTheTimeLimit, bootPoll: Duration = .milliseconds(20)) async -> DaemonSession {
            let token = await token()
            let socket = socket
            return DaemonSession(sessionID: session, bootWait: bootWait, bootPoll: bootPoll) {
                try await DaemonClient.connect(socketPath: socket, clientKind: .tool, token: token)
            }
        }

        /// The worker's `touch` requests so far.
        func touches() async -> [SimWorkerRequest] {
            await worker.requests.filter { $0.op == "touch" }
        }
    }

    private struct SetupFailed: Error {}

    /// A worker with every agent capability and an empty 402x874 ui tree.
    static func worker(hangOps: Set<String> = []) async -> StubWorker {
        let worker = StubWorker(capabilities: ["accessibility", "keyboard", "hid"], hangOps: hangOps)
        await worker.setReply("uiTree", result: ["width": "402", "height": "874", "elements": "[]"])
        return worker
    }

    private static func run(
        _ simctl: DeviceSimctl = DeviceSimctl([udid: "Booted", other: "Shutdown"]),
        worker supplied: StubWorker? = nil,
        _ body: (Rig) async throws -> Void
    ) async throws {
        let worker: StubWorker
        if let supplied { worker = supplied } else { worker = await Self.worker() }
        let temp = try TempDir()
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        // Both devices belong to the session's checkout, so an omitted udid resolves among them (#1017).
        var values = await StubClaude.environment()
        values["XCSLOT_HOME"] = paths.xcslotHome.path
        let environment = values
        try FixtureSlotStore(home: paths.xcslotHome).writeSims(
            [Self.udid, Self.other].map { .init(udid: $0, worktree: repo.canonicalized.path) })
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { CoverageEnvironment.adding(to: environment) }, terminalShell: nil, registry: ProcessGroupRegistry(), xcslotBinary: try FixtureSlotStore.binary(),
            simctl: simctl, simWorkerFactory: { _ in worker }, simulatorStatePollInterval: .seconds(3600)
        )
        try await daemon.start()
        let rig: Rig
        do {
            let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
            defer { Task { await client.close() } }
            guard let home = try await client.addProjectWithRootSession(path: repo.path)?.session,
                  let agent = await daemon.manager.store.session(home)?.agents.first?.id else { throw SetupFailed() }
            rig = Rig(temp: temp, daemon: daemon, session: home, agent: agent, socket: paths.socket, worker: worker, simctl: simctl)
        } catch {
            await daemon.stop()
            temp.remove()
            throw error
        }
        do { try await body(rig) } catch {
            await daemon.stop()
            temp.remove()
            throw error
        }
        await daemon.stop()
        temp.remove()
    }

    // MARK: open, act, close

    @Test(.timeLimit(.minutes(1)))
    func openBootsWaitsAttachesAndShowsTheTab() async throws {
        try await Self.run(DeviceSimctl([Self.udid: "Shutdown"], bootingLists: 2)) { rig in
            let session = await rig.context()
            let harness = MCPHarness(context: session)
            let opened = await harness.callTool(id: 1, "simulator_open", arguments: #"{"udid": "\#(Self.udid)"}"#)
            #expect(opened.isError == false, "\(opened.text ?? "")")
            #expect(rig.simctl.calls.contains(["boot", Self.udid]))
            #expect(await rig.daemon.simulators.isAttached(Self.udid))
            let tabs = await rig.daemon.manager.store.session(rig.session)?.simulatorTabs ?? []
            #expect(tabs.map(\.udid) == [Self.udid])
            let tab = tabs.first?.id.local ?? "?"
            #expect(opened.text == "Opened \(Self.udid) iPhone 6A (iOS 27.0) Booted (this session), shown in this session's simulator tab (simulator:\(tab)). \(SimulatorTools.nowCurrent)")
            #expect(await session.heldSimulators() == [Self.udid: 0])
            // Opening again reuses the tab and boots nothing.
            _ = await harness.callTool(id: 2, "simulator_open")
            #expect(rig.simctl.calls.filter { $0.first == "boot" }.count == 1)
            #expect(await rig.daemon.manager.store.session(rig.session)?.simulatorTabs?.count == 1)

            let closed = await harness.callTool(id: 3, "simulator_close", arguments: #"{"udid": "\#(Self.udid)"}"#)
            #expect(closed.text == "Shut down \(Self.udid). Closed its tab (simulator:\(tab)).")
            #expect(rig.simctl.calls.contains(["shutdown", Self.udid]))
            #expect(await rig.daemon.simulators.isAttached(Self.udid) == false)
            #expect(await session.heldSimulators().isEmpty)
            // #1350: its tab closes with it.
            #expect(await rig.daemon.manager.store.session(rig.session)?.simulatorTabs?.isEmpty ?? true)
            await harness.finish()
        }
    }

    /// #1256: a session owns several simulators booted together; an omitted udid targets the one opened last, a new tool
    /// process (no current one) lists them, and a udid no session owns gets the shared note.
    @Test(.timeLimit(.minutes(1)))
    func severalOwnedSimulatorsTargetTheCurrentOne() async throws {
        let shared = "8C3E2A66-3F4D-4B9A-9E53-23456789ABCD"
        try await Self.run(DeviceSimctl([Self.udid: "Booted", Self.other: "Shutdown", shared: "Booted"])) { rig in
            let harness = MCPHarness(context: await rig.context())
            let opened = await harness.callTool(id: 1, "simulator_open", arguments: #"{"udid": "\#(Self.other)", "reveal": false}"#)
            #expect(opened.text?.hasSuffix(SimulatorTools.nowCurrent) == true, "\(opened.text ?? "")")
            let listed = await harness.callTool(id: 2, "simulator_list")
            #expect(listed.text == """
                \(Self.udid) iPhone 6A (iOS 27.0) Booted (this session)
                \(Self.other) iPhone 7B (iOS 27.0) Booted (this session, current)
                \(shared) iPhone 8C (iOS 27.0) Booted
                """)
            let tapped = await harness.callTool(id: 3, "simulator_tap", arguments: #"{"x": 0.5, "y": 0.5}"#)
            #expect(tapped.text == "Tapped (0.500, 0.500) on \(Self.other).", "\(tapped.text ?? "")")
            let foreign = await harness.callTool(id: 4, "simulator_tap", arguments: #"{"x": 0.5, "y": 0.5, "udid": "\#(shared)"}"#)
            #expect(foreign.text == "Tapped (0.500, 0.500) on \(shared).\n\(SimulatorTools.sharedNote(shared))", "\(foreign.text ?? "")")
            await harness.finish()

            let fresh = MCPHarness(context: await rig.context())
            let ambiguous = await fresh.callTool(id: 1, "simulator_tap", arguments: #"{"x": 0.5, "y": 0.5}"#)
            #expect(ambiguous.isError == true)
            #expect(ambiguous.text?.hasPrefix("2 of this session's simulators are booted and none is current") == true, "\(ambiguous.text ?? "")")
            #expect(ambiguous.text?.contains("\n\(Self.other) iPhone 7B (iOS 27.0) Booted (this session)") == true)
            await fresh.finish()
        }
    }

    /// #1368: `simulator_run` through the daemon: the worker's identifier reaches the tool, a step names the element by it
    /// and the tap lands at its middle; a tool connection asking for another session's device gets nothing done.
    @Test(.timeLimit(.minutes(1)))
    func runTapsAnElementByItsIdAndOtherSessionsAreRefused() async throws {
        let worker = await Self.worker()
        let elements = #"[{"enabled":true,"h":0.25,"identifier":"login.submit","label":"Sign In","role":"Button","w":0.5,"x":0.25,"y":0.5}]"#
        await worker.setReply("uiTree", result: ["width": "402", "height": "874", "elements": elements])
        try await Self.run(worker: worker) { rig in
            let harness = MCPHarness(context: await rig.context())
            let ran = await harness.callTool(id: 1, "simulator_run", arguments: #"""
                {"udid": "\#(Self.udid)", "steps": [{"action": "tap", "id": "login.submit"}, {"action": "assert", "label": "Sign In"}]}
                """#)
            #expect(ran.isError == false, "\(ran.text ?? "")")
            #expect(ran.text?.contains(#"Button "Sign In" id="login.submit" tap=(0.500,0.625)"#) == true, "\(ran.text ?? "")")
            let touches = await rig.touches()
            #expect(touches.count == 2)
            #expect(touches.first?.args["x"] == "0.500000" && touches.first?.args["y"] == "0.625000", "\(touches)")
            await harness.finish()

            // A connection scoped to this session naming another one: the daemon refuses before any device is touched.
            let token = await rig.token()
            let socket = rig.socket
            let foreign = DaemonSession(sessionID: SessionID(host: rig.session.host, local: "elsewhere")) {
                try await DaemonClient.connect(socketPath: socket, clientKind: .tool, token: token)
            }
            let outsider = MCPHarness(context: foreign)
            let refused = await outsider.callTool(id: 1, "simulator_run", arguments: #"""
                {"udid": "\#(Self.udid)", "steps": [{"action": "tap", "x": 0.5, "y": 0.5}]}
                """#)
            #expect(refused.isError == true, "\(refused.text ?? "")")
            #expect(refused.text?.hasPrefix("Step 1 of 1 failed") == true, "\(refused.text ?? "")")
            #expect(await rig.touches().count == 2)
            await outsider.finish()
        }
    }

    /// #1349: opening another device switches the session's simulator tab (through the tool scope's `setTabDevice`) and
    /// lets go of the device it showed; `new_tab` adds a second tab.
    @Test(.timeLimit(.minutes(1)))
    func openingAnotherDeviceSwitchesTheTab() async throws {
        try await Self.run(DeviceSimctl([Self.udid: "Booted", Self.other: "Booted"])) { rig in
            let session = await rig.context()
            let harness = MCPHarness(context: session)
            let first = await harness.callTool(id: 1, "simulator_open", arguments: #"{"udid": "\#(Self.udid)", "reveal": false}"#)
            #expect(first.isError == false, "\(first.text ?? "")")
            let tab = try #require(await rig.daemon.manager.store.session(rig.session)?.simulatorTabs?.first?.id)

            let second = await harness.callTool(id: 2, "simulator_open", arguments: #"{"udid": "\#(Self.other)", "reveal": false}"#)
            #expect(second.text?.contains("(simulator:\(tab.local)). It showed \(Self.udid) before, still booted") == true, "\(second.text ?? "")")
            #expect(await rig.daemon.manager.store.session(rig.session)?.simulatorTabs?.map { [$0.id.local, $0.udid] } == [[tab.local, Self.other]])
            #expect(await session.heldSimulators().keys.sorted() == [Self.other])

            let third = await harness.callTool(id: 3, "simulator_open", arguments: #"{"udid": "\#(Self.udid)", "reveal": false, "new_tab": true}"#)
            #expect(third.isError == false && third.text?.contains("It showed") == false, "\(third.text ?? "")")
            let tabs = await rig.daemon.manager.store.session(rig.session)?.simulatorTabs ?? []
            #expect(tabs.map(\.udid) == [Self.other, Self.udid])
            await harness.finish()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func inputSeqIsMonotonicAcrossCallsAndRestartsAfterAReconnect() async throws {
        try await Self.run { rig in
            let session = await rig.context()
            let harness = MCPHarness(context: session)
            #expect(await harness.callTool(id: 1, "simulator_tap", arguments: #"{"x": 0.1, "y": 0.2}"#).isError == false)
            #expect(await harness.callTool(id: 2, "simulator_tap", arguments: #"{"x": 0.3, "y": 0.4}"#).isError == false)
            let swiped = await harness.callTool(id: 3, "simulator_swipe", arguments: #"{"x1": 0.5, "y1": 0.9, "x2": 0.5, "y2": 0.1, "durationMs": 0}"#)
            #expect(swiped.isError == false, "\(swiped.text ?? "")")
            // A batch whose seq isn't above the last is dropped silently: every event arriving proves 1, 2, … in order.
            #expect(await rig.touches().count == 2 + 2 + 4)
            #expect(await session.heldSimulators() == [Self.udid: 6])
            #expect(await rig.touches().last?.args["phase"] == "up")

            await session.dropConnection()
            #expect(await harness.callTool(id: 4, "simulator_tap", arguments: #"{"x": 0.5, "y": 0.5}"#).isError == false)
            #expect(await rig.touches().count == 10)
            #expect(await session.heldSimulators() == [Self.udid: 1])
            #expect(await rig.daemon.simulators.isAttached(Self.udid))
            await harness.finish()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aHoldDroppedByTheDaemonIsTakenAgain() async throws {
        try await Self.run { rig in
            let session = await rig.context()
            #expect(try await session.simulatorUITree(udid: Self.udid).elements.isEmpty)
            // Someone else detaches the device: the daemon forgets every hold.
            try await rig.daemon.simulators.detach(SimulatorDeviceParams(sessionID: rig.session, udid: Self.udid))
            try await session.simulatorTouch(udid: Self.udid, events: [SimulatorTouch(phase: .down, x: 0.5, y: 0.5, pointer: 0)])
            try await session.simulatorTouch(udid: Self.udid, events: [SimulatorTouch(phase: .up, x: 0.5, y: 0.5, pointer: 0)])
            #expect(await rig.touches().count == 2)
            #expect(await session.heldSimulators() == [Self.udid: 2])
        }
    }

    /// Only `simulatorNotAttached` means the hold is gone: a `simulatorUnavailable` refusal is the answer, never a
    /// re-attach + resend, whatever its text says (here a worker refusal worded like the old hold refusal).
    @Test(.timeLimit(.minutes(1)))
    func onlyTheNotAttachedCodeTakesTheHoldAgain() async throws {
        let worker = StubWorker(capabilities: ["accessibility"])
        await worker.setReply("uiTree", ok: false, message: "Attach the simulator first")
        try await Self.run(worker: worker) { rig in
            let session = await rig.context()
            do {
                _ = try await session.simulatorUITree(udid: Self.udid)
                Issue.record("expected the refusal")
            } catch {
                #expect("\(error)".contains("Attach the simulator first"), "\(error)")
            }
            #expect(await worker.requests.filter { $0.op == "uiTree" }.count == 1)
            #expect(await session.heldSimulators() == [Self.udid: 0])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func uiTreeTypeButtonSettingsAndAppReachTheDevice() async throws {
        let worker = StubWorker(capabilities: ["accessibility", "keyboard", "hid"])
        let elements = #"[{"role":"button","label":"Go","x":0.1,"y":0.2,"w":0.2,"h":0.1,"enabled":true}]"#
        await worker.setReply("uiTree", result: ["width": "402", "height": "874", "elements": elements])
        try await Self.run(worker: worker) { rig in
            let harness = MCPHarness(context: await rig.context())
            let tree = await harness.callTool(id: 1, "simulator_ui_tree")
            #expect(tree.text?.split(separator: "\n").last == #"button "Go" tap=(0.200,0.250) frame=(0.100,0.200,0.200,0.100)"#, "\(tree.text ?? "")")
            #expect(await harness.callTool(id: 2, "simulator_type", arguments: #"{"text": "hi", "keys": ["return"]}"#).isError == false)
            let text = await worker.requests.first { $0.op == "text" }
            #expect(text?.args["text"] == "hi")
            #expect(text?.args["keys"] == "return")
            #expect(await harness.callTool(id: 3, "simulator_button", arguments: #"{"button": "home"}"#).isError == false)
            #expect(await worker.requests.contains { $0.op == "button" && $0.args["name"] == "home" })
            let folded = await harness.callTool(id: 5, "simulator_fold", arguments: #"{"angle": 90}"#)
            #expect(folded.isError == true && folded.text == "This simulator can't be folded", "\(folded.text ?? "")")
            #expect(await worker.requests.contains { $0.op == "fold" } == false)
            let launched = await harness.callTool(id: 4, "simulator_app", arguments: #"{"action": "launch", "value": "com.example.App"}"#)
            // The fake simctl routes no `launch`: its failure is the daemon's refusal, passed on.
            #expect(launched.isError == true)
            #expect(rig.simctl.calls.contains(["launch", Self.udid, "com.example.App"]))
            await harness.finish()
        }
    }

    /// #1286: rotate to landscape and back, and recover, through the daemon's tab path.
    @Test(.timeLimit(.minutes(1)))
    func rotateAndRecoverReachTheDevice() async throws {
        let worker = StubWorker(capabilities: ["hid", "rotation"])
        await worker.trackRotation()
        try await Self.run(worker: worker) { rig in
            let harness = MCPHarness(context: await rig.context())
            let landscape = await harness.callTool(id: 1, "simulator_rotate", arguments: #"{"orientation": "landscapeLeft"}"#)
            #expect(landscape.text == "Rotated \(Self.udid) to landscapeLeft (270° clockwise from portrait).", "\(landscape.text ?? "")")
            let back = await harness.callTool(id: 2, "simulator_rotate", arguments: #"{"orientation": "portrait"}"#)
            #expect(back.text == "Rotated \(Self.udid) to portrait (0° clockwise from portrait).", "\(back.text ?? "")")
            #expect(await worker.orientationSets == ["landscapeLeft", "portrait"])
            let recovered = await harness.callTool(id: 3, "simulator_recover")
            #expect(recovered.isError == false, "\(recovered.text ?? "")")
            #expect(await worker.invalidations == 1)
            await harness.finish()
        }
    }

    // MARK: refusals

    @Test(.timeLimit(.minutes(1)))
    func theDaemonsRefusalIsTheToolErrorVerbatim() async throws {
        let worker = StubWorker(capabilities: ["hid"])
        await worker.setReasons(["keyboard": "no HID keyboard on this runtime"])
        try await Self.run(worker: worker) { rig in
            let harness = MCPHarness(context: await rig.context())
            let typed = await harness.callTool(id: 1, "simulator_type", arguments: #"{"text": "x"}"#)
            #expect(typed.isError == true)
            #expect(typed.text == "Typing into the simulator isn't available: no HID keyboard on this runtime")
            let unknown = await harness.callTool(id: 2, "simulator_open", arguments: #"{"udid": "00000000-0000-0000-0000-000000000000"}"#)
            #expect(unknown.text == "No simulator 00000000-0000-0000-0000-000000000000 on this Mac: simulator_list lists them.")
            await harness.finish()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anotherSessionsTokenIsRefusedByTheDaemon() async throws {
        try await Self.run { rig in
            let token = await rig.token()
            // A context claiming another session: every request names it, the daemon refuses each.
            let stranger = SessionID(host: rig.session.host, local: "elsewhere")
            let harness = MCPHarness(context: DaemonSession(socket: rig.socket, token: token, sessionID: stranger))
            let listed = await harness.callTool(id: 1, "simulator_list")
            #expect(listed.isError == true)
            #expect(listed.text?.contains("not allowed for this tool") == true, "\(listed.text ?? "")")
            let tapped = await harness.callTool(id: 2, "simulator_tap", arguments: #"{"x": 0.5, "y": 0.5, "udid": "\#(Self.udid)"}"#)
            #expect(tapped.text?.contains("not allowed for this tool") == true, "\(tapped.text ?? "")")
            #expect(await rig.touches().isEmpty)
            #expect(await rig.daemon.simulators.isAttached(Self.udid) == false)
            await harness.finish()
        }
    }

    // MARK: lost connections

    /// Fails chosen sends (1-based per connection, the hello is send 1) of chosen connections (1-based); `forwards`: the
    /// failing frame still reaches the daemon (an answer lost on the way back).
    final class Faults: Sendable {
        private struct State {
            var connections = 0
            var failures: Set<[Int]>
        }
        private let state: Mutex<State>
        let forwards: Bool
        init(failing: Set<[Int]>, forwards: Bool) {
            state = Mutex(State(failures: failing))
            self.forwards = forwards
        }
        var connectionCount: Int { state.withLock { $0.connections } }
        func connect() -> Int { state.withLock { $0.connections += 1; return $0.connections } }
        func shouldFail(connection: Int, send: Int) -> Bool { state.withLock { $0.failures.remove([connection, send]) != nil } }
    }

    struct FaultyTransport: FrameTransport {
        let base: SocketTransport
        let faults: Faults
        let connection: Int
        let sends = BrowserToolsTests.FaultyTransport.Counter()
        private let lossy: BrowserToolsTests.LossyFrames
        struct Lost: Error {}
        init(base: SocketTransport, faults: Faults, connection: Int) {
            self.base = base
            self.faults = faults
            self.connection = connection
            lossy = BrowserToolsTests.LossyFrames(base: base)
        }
        var frames: AsyncThrowingStream<Frame, any Error> { lossy.frames }
        func start() async throws { try await base.start() }
        func cancel() { base.cancel() }
        func send(_ frame: Frame) async throws {
            if faults.shouldFail(connection: connection, send: sends.next()) {
                // Lost before the frame goes out: its answer can't reach the client ahead of the error. A forwarded frame
                // fails only once its answer came back, so the daemon did act on it (#615).
                lossy.lose()
                if faults.forwards {
                    try await base.send(frame)
                    _ = await waitFor { lossy.droppedAnswers >= 1 }
                }
                throw Lost()
            }
            try await base.send(frame)
        }
    }

    private static func faultySession(_ rig: Rig, faults: Faults) async -> DaemonSession {
        let token = await rig.token()
        let socket = rig.socket
        return DaemonSession(sessionID: rig.session) {
            let connection = faults.connect()
            let base = try await SocketTransport.connect(unixPath: socket.path)
            return try await DaemonClient.connect(transport: FaultyTransport(base: base, faults: faults, connection: connection), clientKind: .tool, token: token)
        }
    }

    private static let tap = #"{"x": 0.5, "y": 0.5}"#

    @Test(.timeLimit(.minutes(1)))
    func aTouchWhoseAnswerWasLostIsNotResent() async throws {
        try await Self.run { rig in
            // Connection 1: hello, list (resolving the udid), attach, then the touch (send 4) reaches the daemon but fails.
            let faults = Faults(failing: [[1, 4]], forwards: true)
            let harness = MCPHarness(context: await Self.faultySession(rig, faults: faults))
            let result = await harness.callTool(id: 1, "simulator_tap", arguments: Self.tap)
            #expect(result.isError == true)
            #expect(result.text?.hasPrefix("The connection to Percolator was lost while sending the touch") == true, "\(result.text ?? "")")
            #expect(result.text?.contains("simulator_screenshot") == true)
            #expect(faults.connectionCount == 1)
            // The forwarded touch is applied once (its answer lost on the way back), never twice.
            #expect(await waitFor { await rig.touches().count == 2 })
            // The next call reconnects, holds the device again and starts its seq over.
            #expect(await harness.callTool(id: 2, "simulator_tap", arguments: Self.tap).isError == false)
            #expect(faults.connectionCount == 2)
            #expect(await waitFor { await rig.touches().count == 4 })
            await harness.finish()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aLostAttachIsRetriedBeforeTheTouchGoesOut() async throws {
        try await Self.run { rig in
            // Connection 1: hello, list, then the attach (send 3) never leaves.
            let faults = Faults(failing: [[1, 3]], forwards: false)
            let harness = MCPHarness(context: await Self.faultySession(rig, faults: faults))
            let result = await harness.callTool(id: 1, "simulator_tap", arguments: Self.tap)
            #expect(result.isError == false, "\(result.text ?? "")")
            #expect(faults.connectionCount == 2)
            #expect(await rig.touches().count == 2)
            await harness.finish()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aLostUITreeIsResentOnceOnANewHold() async throws {
        try await Self.run { rig in
            // Connection 1: hello, attach, then the uiTree (send 3) reaches the daemon and its answer is lost.
            let faults = Faults(failing: [[1, 3]], forwards: true)
            let session = await Self.faultySession(rig, faults: faults)
            let tree = try await session.simulatorUITree(udid: Self.udid)
            #expect(tree.width == 402)
            #expect(faults.connectionCount == 2)
            #expect(await waitFor { await rig.worker.requests.filter { $0.op == "uiTree" }.count == 2 })
            #expect(await session.heldSimulators() == [Self.udid: 0])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelledUITreeEndsTheCallAndTheSessionCarriesOn() async throws {
        let worker = await Self.worker(hangOps: ["uiTree"])
        try await Self.run(worker: worker) { rig in
            let session = await rig.context()
            let call = Task { try await session.simulatorUITree(udid: Self.udid) }
            #expect(await waitFor { await worker.requests.contains { $0.op == "uiTree" } })
            call.cancel()
            await #expect(throws: CancellationError.self) { try await call.value }
            let udids = try await session.simulators().map(\.udid)
            #expect(udids.contains(Self.udid))
            await worker.unhang("uiTree")
        }
    }

    // MARK: boot deadline

    @Test func theBootWaitStaysUnderCommonClientToolTimeouts() {
        // Codex and others give a tool call 60 s and ignore cancellation.
        #expect(DaemonSession.defaultBootWait == .seconds(45))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSlowBootSaysStillBootingAndOpeningAgainKeepsWaiting() async throws {
        try await Self.run(DeviceSimctl([Self.udid: "Shutdown"], bootLeaves: "Booting")) { rig in
            let session = await rig.context(bootWait: .milliseconds(300))
            let harness = MCPHarness(context: session)
            let open = #"{"udid": "\#(Self.udid)"}"#
            let started = ContinuousClock.now
            let first = await harness.callTool(id: 1, "simulator_open", arguments: open)
            #expect(ContinuousClock.now - started < TestTiming.prompt)
            #expect(first.isError == true)
            #expect(first.text == "\(Self.udid) is still booting: call simulator_open again to keep waiting.", "\(first.text ?? "")")
            // Again while booting: no second boot, the same answer.
            let second = await harness.callTool(id: 2, "simulator_open", arguments: open)
            #expect(second.text == first.text)
            #expect(rig.simctl.boots == 1)
            #expect(await session.heldSimulators().isEmpty)
            rig.simctl.set(Self.udid, "Booted")
            let third = await harness.callTool(id: 3, "simulator_open", arguments: open)
            #expect(third.isError == false, "\(third.text ?? "")")
            #expect(rig.simctl.boots == 1)
            #expect(await session.heldSimulators() == [Self.udid: 0])
            await harness.finish()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aBootThatFallsBackToShutdownFailsFast() async throws {
        try await Self.run(DeviceSimctl([Self.udid: "Shutdown"], bootLeaves: "Shutdown")) { rig in
            let session = await rig.context(bootWait: .seconds(30))
            let started = ContinuousClock.now
            let opened = await MCPHarness(context: session).callTool(id: 1, "simulator_open", arguments: #"{"udid": "\#(Self.udid)"}"#)
            #expect(ContinuousClock.now - started < TestTiming.prompt)
            #expect(opened.isError == true)
            #expect(opened.text == "\(Self.udid) shut down again instead of booting: check simulator_list, then call simulator_open again.",
                    "\(opened.text ?? "")")
            #expect(rig.simctl.boots == 1)
            #expect(await rig.daemon.simulators.isAttached(Self.udid) == false)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func closingAnAlreadyShutDownDeviceShutsNothingDown() async throws {
        try await Self.run(DeviceSimctl([Self.udid: "Shutdown"])) { rig in
            let session = await rig.context()
            let closed = await MCPHarness(context: session).callTool(id: 1, "simulator_close", arguments: #"{"udid": "\#(Self.udid)"}"#)
            #expect(closed.isError == false, "\(closed.text ?? "")")
            #expect(closed.text == "Shut down \(Self.udid).")
            #expect(!rig.simctl.calls.contains { $0.first == "shutdown" })
            #expect(await session.heldSimulators().isEmpty)
        }
    }

    // MARK: input lane

    @Test(.timeLimit(.minutes(1)))
    func inputCallsReachTheDaemonInArrivalOrder() async throws {
        let worker = await Self.worker(hangOps: ["touch"])
        try await Self.run(worker: worker) { rig in
            let session = await rig.context()
            func tap(_ x: Double) -> Task<Void, any Error> {
                Task {
                    try await session.simulatorTouch(udid: Self.udid, events: [
                        SimulatorTouch(phase: .down, x: x, y: 0.5, pointer: 0), SimulatorTouch(phase: .up, x: x, y: 0.5, pointer: 0),
                    ])
                }
            }
            let first = tap(0.1)
            #expect(await waitFor { await rig.touches().count == 1 })
            let second = tap(0.2)
            #expect(await waitFor { await session.queuedInputCount() == 1 })
            let third = tap(0.3)
            #expect(await waitFor { await session.queuedInputCount() == 2 })
            await worker.unhang("touch")
            for call in [first, second, third] { try await call.value }
            #expect(await rig.touches().map { $0.args["x"] ?? "" }
                == ["0.100000", "0.100000", "0.200000", "0.200000", "0.300000", "0.300000"])
            #expect(await session.heldSimulators() == [Self.udid: 3])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentFirstCallsTakeOneHoldAndKeepSeqInOrder() async throws {
        try await Self.run { rig in
            let session = await rig.context()
            let touch = [SimulatorTouch(phase: .down, x: 0.5, y: 0.5, pointer: 0), SimulatorTouch(phase: .up, x: 0.5, y: 0.5, pointer: 0)]
            async let tree = session.simulatorUITree(udid: Self.udid)
            async let tap1: Void = session.simulatorTouch(udid: Self.udid, events: touch)
            async let tap2: Void = session.simulatorTouch(udid: Self.udid, events: touch)
            _ = try await (tree, tap1, tap2)
            #expect(await rig.daemon.simulators.holders(udid: Self.udid).count == 1)
            #expect(await session.heldSimulators() == [Self.udid: 2])
            // A batch at or below the last seq would be dropped silently: all four events arriving = 1 then 2.
            #expect(await rig.touches().count == 4)
        }
    }

    /// Down…up runs of the worker's touches; nil when a down arrives before the previous gesture's up.
    private static func gestures(_ touches: [SimWorkerRequest]) -> [[String]]? {
        var runs: [[String]] = []
        var open: [String]?
        for phase in touches.map({ $0.args["phase"] ?? "?" }) {
            if phase == "down" {
                guard open == nil else { return nil }
                open = [phase]
            } else {
                guard open != nil else { return nil }
                open?.append(phase)
                if phase == "up" {
                    runs.append(open ?? [])
                    open = nil
                }
            }
        }
        return open == nil ? runs : nil
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentSwipesAndATapNeverInterleave() async throws {
        try await Self.run { rig in
            let session = await rig.context()
            let swipe = JSONValue.object(["x1": .number(0.5), "y1": .number(0.9), "x2": .number(0.5), "y2": .number(0.1), "durationMs": .number(80)])
            async let first = SimulatorTools.swipe.call(swipe, context: session)
            async let second = SimulatorTools.swipe.call(swipe, context: session)
            async let tapped = SimulatorTools.tap.call(.object(["x": .number(0.2), "y": .number(0.2)]), context: session)
            let results = await [first, second, tapped]
            #expect(results.allSatisfy { !$0.isError }, "\(results.map(\.text))")
            let touches = await rig.touches()
            let runs = Self.gestures(touches)
            #expect(runs?.count == 3, "\(touches.map { $0.args["phase"] ?? "?" })")
            #expect(runs?.filter { $0.count == 2 + 4 }.count == 2)
            #expect(runs?.filter { $0 == ["down", "up"] }.count == 1)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aHoldDroppedMidSwipeStopsTheSwipeInsteadOfResendingIt() async throws {
        try await Self.run { rig in
            let session = await rig.context()
            let daemon = rig.daemon, params = SimulatorDeviceParams(sessionID: rig.session, udid: Self.udid)
            let sleeps = Mutex(0)
            // Before the second move: someone else detaches the device (the daemon forgets every hold).
            let swipe = SimulatorTools.makeSwipe { _ in
                if sleeps.withLock({ $0 += 1; return $0 }) == 1 { try await daemon.simulators.detach(params) }
            }
            let result = await swipe.call(
                .object(["x1": .number(0), "y1": .number(0), "x2": .number(1), "y2": .number(1), "durationMs": .number(80)]), context: session)
            #expect(result.isError == true)
            #expect(result.text == """
                The simulator was detached during the swipe (released, shut down or erased elsewhere), so the rest of it wasn't \
                sent: check with simulator_screenshot or simulator_ui_tree before retrying.
                """, "\(result.text)")
            // No move after the detach: the down and the first move, then only the lift.
            #expect(await rig.touches().map { $0.args["phase"] ?? "?" } == ["down", "move", "up"])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aConnectionLostMidSwipeStopsTheSwipeInsteadOfMovingOnANewHold() async throws {
        try await Self.run { rig in
            let session = await rig.context()
            let sleeps = Mutex(0)
            let swipe = SimulatorTools.makeSwipe { _ in
                if sleeps.withLock({ $0 += 1; return $0 }) == 1 { await session.dropConnection() }
            }
            let result = await swipe.call(
                .object(["x1": .number(0), "y1": .number(0), "x2": .number(1), "y2": .number(1), "durationMs": .number(80)]), context: session)
            #expect(result.isError == true)
            #expect(result.text.hasPrefix("The connection to Percolator was lost during the swipe"), "\(result.text)")
            #expect(await rig.touches().map { $0.args["phase"] ?? "?" } == ["down", "move", "up"])
        }
    }
}
