import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorSimWorkerKit
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SimWorkerClientTests {
    @Test func helloReturnsCapabilities() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax", "touch"])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        let caps = try await client.capabilities()
        #expect(caps == ["ax", "touch"])
        await client.stop()
    }

    @Test func helloReasonsAreTheReasonKeysWithThePrefixStripped() async throws {
        let worker = try FakeSimWorker(capabilities: ["hid"], helloExtras: ["reason.axSettings": "no SDK", "xcode": "/X"])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        #expect(await client.helloReasons() == [:])
        _ = try await client.capabilities()
        #expect(await client.helloReasons() == ["axSettings": "no SDK"])
        await client.stop()
        #expect(await client.helloReasons() == [:])
    }

    @Test func invalidatingCapabilitiesMakesTheNextAskReHello() async throws {
        let worker = try FakeSimWorker(capabilities: ["hid"], helloExtras: ["reason.axSettings": "no SDK"])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        _ = try await client.capabilities()
        _ = try await client.capabilities()
        #expect(worker.log().components(separatedBy: "recv hello").count - 1 == 1)
        await client.invalidateCapabilities()
        #expect(await client.helloReasons() == [:])
        _ = try await client.capabilities()
        #expect(worker.log().components(separatedBy: "recv hello").count - 1 == 2)
        #expect(await client.helloReasons() == ["axSettings": "no SDK"])
        #expect(worker.launchCount == 1)
        await client.stop()
    }

    @Test func axSetRoundTrips() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        let reply = try await client.send(SimWorkerRequest(op: "axSet", args: ["key": "reduceMotion", "value": "on"]))
        #expect(reply.ok)
        #expect(worker.log().contains("axSet reduceMotion on"))
        #expect(worker.log().contains("launch A1"))
        await client.stop()
    }

    @Test func crashRestartsOnceThenFuses() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"], crashOnOp: "crash")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .milliseconds(10))
        _ = try await client.capabilities()
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        #expect(await client.status == .restarting)
        _ = try await client.capabilities()
        #expect(worker.launchCount == 2)
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        await #expect(throws: ProtocolError.self) { _ = try await client.capabilities() }
        #expect(await client.status == .fused)
        await client.stop()
        #expect(await client.status == .fused)
    }

    @Test func crashMidRequestFailsItWithUnavailable() async throws {
        let worker = try FakeSimWorker(capabilities: [], crashOnOp: "crash")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .milliseconds(10))
        do {
            _ = try await client.send(SimWorkerRequest(op: "crash", args: [:]))
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable)
            #expect(error.message.contains("crashed") || error.message.contains("write failed"))
        }
        await client.stop()
    }

    @Test func recoverClearsTheFuse() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"], crashOnOp: "crash")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .milliseconds(5))
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        #expect(await client.status == .fused)
        await #expect(throws: ProtocolError.self) { _ = try await client.capabilities() }
        await client.recover()
        #expect(await client.status == .stopped)
        #expect(try await client.capabilities() == ["ax"])
        await client.stop()
    }

    @Test func healthyUptimeResetsTheRestartBudget() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"], crashOnOp: "crash")
        let clock = ManualClock()
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .milliseconds(5),
                                     healthyUptime: .milliseconds(50), clock: clock)
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        #expect(await waitFor { await client.status == .restarting })
        async let relaunched = client.capabilities()
        await clock.waitForSleepers(1) // the relaunch delay
        clock.advance(by: .milliseconds(5))
        _ = try await relaunched
        #expect(await client.restartSpent)
        await clock.waitForSleepers(1) // the new launch's healthy-uptime timer (hello's reply disarmed its timeout)
        clock.advance(by: .milliseconds(50))
        #expect(await waitFor { await !client.restartSpent })
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        #expect(await client.status == .restarting)
        await client.stop()
    }

    @Test func stopFailsInFlightRequestAndIsIdempotent() async throws {
        let worker = try FakeSimWorker(capabilities: [], hangOnOp: "hang")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        _ = try await client.capabilities()
        let inFlight = Task { try await client.send(SimWorkerRequest(op: "hang", args: [:])) }
        await worker.waitForLog(containing: "recv hang")
        #expect(await client.timeoutCount == 1)
        await client.stop()
        await client.stop()
        await #expect(throws: ProtocolError.self) { _ = try await inFlight.value }
        #expect(await client.pendingCount == 0)
        #expect(await client.timeoutCount == 0)
        #expect(await client.status == .stopped)
    }

    @Test func stopTerminatesTheChild() async throws {
        let worker = try FakeSimWorker(capabilities: [])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        _ = try await client.capabilities()
        await client.stop()
        #expect(await client.status == .stopped)
    }

    @Test func sendAfterStopThrowsAndSpawnsNothing() async throws {
        let worker = try FakeSimWorker(capabilities: [])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        await client.stop()
        await #expect(throws: ProtocolError.self) { _ = try await client.send(SimWorkerRequest(op: "hello", args: [:])) }
        await #expect(throws: ProtocolError.self) { _ = try await client.capabilities() }
        await client.recover()
        await #expect(throws: ProtocolError.self) { _ = try await client.capabilities() }
        #expect(worker.launchCount == 0)
    }

    @Test func aSendWaitingOutTheRestartDelayDoesNotRelaunchAfterStop() async throws {
        let worker = try FakeSimWorker(capabilities: [], crashOnOp: "crash")
        // A frozen clock: the restart delay never runs out on its own, however slow the machine.
        let clock = ManualClock()
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .seconds(5), clock: clock)
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        #expect(await client.status == .restarting)
        let waiting = Task { try await client.send(SimWorkerRequest(op: "hello", args: [:])) }
        await clock.waitForSleepers(1)
        await client.stop()
        clock.advance(by: .seconds(5))
        do {
            _ = try await waiting.value
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable)
        }
        #expect(worker.launchCount == 1)
        #expect(await client.status == .stopped)
    }

    @Test func requestTimeoutFailsAHungRequest() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"], hangOnOp: "hang")
        let clock = ManualClock()
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", timeouts: SimWorkerTimeouts(standard: .seconds(1)),
                                     clock: clock)
        _ = try await client.capabilities()
        async let hung = client.send(SimWorkerRequest(op: "hang", args: [:]))
        await worker.waitForLog(containing: "recv hang")
        await clock.waitForSleepers(2) // the healthy-uptime timer and the request's timeout
        clock.advance(by: .seconds(1))
        do {
            _ = try await hung
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable)
            #expect(error.message.contains("timed out"))
        }
        // The child survived: a non-cached op round-trips on the same launch.
        #expect(try await client.send(SimWorkerRequest(op: "axSet", args: ["key": "a", "value": "b"])).ok)
        #expect(worker.launchCount == 1)
        #expect(await client.pendingCount == 0)
        #expect(await client.timeoutCount == 0)
        await client.stop()
    }

    @Test func cancellingASendRemovesItsPendingEntry() async throws {
        let worker = try FakeSimWorker(capabilities: [], hangOnOp: "hang")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        let inFlight = Task { try await client.send(SimWorkerRequest(op: "hang", args: [:])) }
        await worker.waitForLog(containing: "recv hang")
        inFlight.cancel()
        await #expect(throws: CancellationError.self) { _ = try await inFlight.value }
        #expect(await client.pendingCount == 0)
        #expect(await client.timeoutCount == 0)
        await client.stop()
    }

    @Test func fullPipeWriteDoesNotBlockTheActor() async throws {
        let worker = try FakeSimWorker(capabilities: [], neverReads: true)
        // The write deadline is real time: 40 s keeps it from failing the write before the probe on a loaded machine,
        // and stays under the time limit, so an actor held by the write shows as a slow probe instead of a hang.
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", writeTimeout: .seconds(40))
        let sending = Task {
            try await client.send(SimWorkerRequest(op: "axSet", args: ["key": "k", "value": String(repeating: "a", count: 2 << 20)]))
        }
        #expect(await waitFor { await client.pendingCount == 1 }) // launched and registered, however slowly
        try await Task.sleep(for: .milliseconds(300)) // the write is stuck on the full pipe by now
        let probeStart = ContinuousClock.now
        let status = await client.status
        let pending = await client.pendingCount
        #expect(ContinuousClock.now - probeStart < TestTiming.prompt)
        #expect(status == .running)
        #expect(pending == 1) // still waiting: the write has not failed yet
        await client.stop()
        await #expect(throws: ProtocolError.self) { _ = try await sending.value }
        #expect(await client.pendingCount == 0)
        #expect(await client.timeoutCount == 0)
    }

    @Test func writeTimeoutFailsTheRequestAndKillsTheChild() async throws {
        let worker = try FakeSimWorker(capabilities: [], neverReads: true)
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .seconds(30), writeTimeout: .milliseconds(200))
        do {
            _ = try await client.send(SimWorkerRequest(op: "axSet", args: ["key": "k", "value": String(repeating: "a", count: 2 << 20)]))
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable)
            #expect(error.message.contains("write failed"))
        }
        // The child was terminated: its output ended, so the crash path consumed the restart budget.
        try await waitWhileRunning(client)
        #expect(await client.status == .restarting)
        #expect(await client.pendingCount == 0)
        #expect(await client.timeoutCount == 0)
        await client.stop()
    }

    @Test func sendFromAnAlreadyCancelledTaskThrowsWithoutLaunching() async throws {
        let worker = try FakeSimWorker(capabilities: [])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        let sending = Task {
            _ = try? await Task.sleep(for: .seconds(60)) // returns immediately once cancelled
            return try await client.send(SimWorkerRequest(op: "hello", args: [:]))
        }
        sending.cancel()
        await #expect(throws: CancellationError.self) { _ = try await sending.value }
        #expect(worker.launchCount == 0)
        #expect(await client.status == .stopped)
        #expect(await client.pendingCount == 0)
        #expect(await client.timeoutCount == 0)
        await client.stop()
    }

    @Test func aReplyDisarmsItsTimeout() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"])
        let clock = ManualClock()
        let client = SimWorkerClient(executable: worker.executable, udid: "A1",
                                     timeouts: SimWorkerTimeouts(standard: .milliseconds(500), hello: .milliseconds(500)), clock: clock)
        #expect(try await client.capabilities() == ["ax"])
        #expect(await client.timeoutCount == 0)
        clock.advance(by: .milliseconds(900)) // well past the timeout: it must not fire a second resume
        await Task.yield()
        #expect(await client.pendingCount == 0)
        #expect(await client.timeoutCount == 0)
        #expect(try await client.send(SimWorkerRequest(op: "axSet", args: ["key": "a", "value": "b"])).ok)
        await client.stop()
    }

    @Test func oneRequestTimingOutDoesNotAffectAnotherThatReplies() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"], hangOnOp: "hang")
        let clock = ManualClock()
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", timeouts: SimWorkerTimeouts(standard: .seconds(2)),
                                     clock: clock)
        _ = try await client.capabilities()
        let hanging = Task { try await client.send(SimWorkerRequest(op: "hang", args: [:])) }
        await worker.waitForLog(containing: "recv hang")
        let reply = try await client.send(SimWorkerRequest(op: "axSet", args: ["key": "a", "value": "b"]))
        #expect(reply.ok)
        #expect(await client.pendingCount == 1)
        #expect(await client.timeoutCount == 1)
        await clock.waitForSleepers(2) // the healthy-uptime timer and the hung request's timeout
        clock.advance(by: .seconds(2))
        do {
            _ = try await hanging.value
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.message.contains("timed out"))
        }
        #expect(await client.pendingCount == 0)
        #expect(await client.timeoutCount == 0)
        await client.stop()
    }

    @Test func failedLaunchConsumesRestartBudget() async throws {
        let missing = FileManager.default.temporaryDirectory.appending(path: "no-such-worker-\(UUID().uuidString)")
        let client = SimWorkerClient(executable: missing, udid: "A1", restartDelay: .milliseconds(20))
        let request = SimWorkerRequest(op: "hello", args: [:])
        do {
            _ = try await client.send(request)
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable)
        }
        #expect(await client.status == .restarting)
        do {
            _ = try await client.send(request)
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable)
        }
        #expect(await client.status == .fused)
        do {
            _ = try await client.send(request)
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .workerFuse)
        }
        await client.stop()
    }

    @Test func recoverIsReachableThroughSimWorking() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"], crashOnOp: "crash")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .milliseconds(5))
        let working: any SimWorking = client
        _ = try? await working.send(SimWorkerRequest(op: "crash", args: [:]))
        _ = try? await working.send(SimWorkerRequest(op: "crash", args: [:]))
        #expect(await working.status == .fused)
        await working.recover()
        #expect(try await working.capabilities() == ["ax"])
        await working.stop()
    }

    // MARK: Wedge recovery

    /// Waits until the client leaves `.running` (the test's time limit bounds it).
    private func waitWhileRunning(_ client: SimWorkerClient) async throws {
        _ = await waitFor { await client.status != .running }
    }

    @Test func consecutiveTimeoutsRestartAWedgedWorkerThroughTheCrashFuse() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"], hangOnOp: "hang")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .milliseconds(10),
                                     timeouts: SimWorkerTimeouts(standard: .milliseconds(300)))
        _ = try await client.capabilities()
        for attempt in 1...2 {
            for _ in 0..<SimWorkerClient.wedgeLimit {
                await #expect(throws: ProtocolError.self) { _ = try await client.send(SimWorkerRequest(op: "hang", args: [:])) }
            }
            try await waitWhileRunning(client)
            // First wedge spends the one relaunch; the second, within `healthyUptime`, trips the fuse.
            #expect(await client.status == (attempt == 1 ? .restarting : .fused))
            if attempt == 1 {
                #expect(try await client.send(SimWorkerRequest(op: "axSet", args: ["key": "a", "value": "b"])).ok)
                #expect(worker.launchCount == 2)
            }
        }
        await client.stop()
    }

    @Test func fewerTimeoutsThanTheLimitKeepTheChild() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"], hangOnOp: "hang")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", timeouts: SimWorkerTimeouts(standard: .milliseconds(300)))
        _ = try await client.capabilities()
        for _ in 0..<(SimWorkerClient.wedgeLimit - 1) {
            await #expect(throws: ProtocolError.self) { _ = try await client.send(SimWorkerRequest(op: "hang", args: [:])) }
        }
        #expect(await client.status == .running)
        #expect(try await client.send(SimWorkerRequest(op: "axSet", args: ["key": "a", "value": "b"])).ok)
        #expect(worker.launchCount == 1)
        await client.stop()
    }

    @Test func workerReportedBusyRepliesCountAndAnOkReplyOfThatOpResetsThem() async throws {
        let worker = try FakeSimWorker(capabilities: ["framebuffer"])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .milliseconds(10))
        _ = try await client.capabilities()
        let busy = SimWorkerRequest(op: "frame", args: ["busy": "1"]), fine = SimWorkerRequest(op: "frame", args: [:])
        for _ in 0..<(SimWorkerClient.wedgeLimit - 1) { #expect(try await client.send(busy).ok == false) }
        #expect(try await client.send(fine).ok) // resets the frame strikes
        for _ in 0..<(SimWorkerClient.wedgeLimit - 1) { #expect(try await client.send(busy).ok == false) }
        #expect(await client.status == .running)
        #expect(worker.launchCount == 1)
        _ = try await client.send(busy) // the limit: wedged capture queue, restart
        try await waitWhileRunning(client)
        #expect(await client.status == .restarting)
        await client.stop()
    }

    @Test func aTimeoutQueuedBehindASlowerEarlierRequestDoesNotCount() async throws {
        // The worker handles one request at a time: touches behind a cold axSet compile time out without a wedge.
        let worker = try FakeSimWorker(capabilities: ["ax"], hangOnOps: ["axGet", "hang"])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1",
                                     timeouts: SimWorkerTimeouts(standard: .milliseconds(300), axSettings: .seconds(30)))
        _ = try await client.capabilities()
        let slow = Task { try await client.send(SimWorkerRequest(op: "axGet", args: ["key": "reduceMotion"])) }
        await worker.waitForLog(containing: "recv axGet")
        for _ in 0..<(SimWorkerClient.wedgeLimit + 1) {
            await #expect(throws: ProtocolError.self) { _ = try await client.send(SimWorkerRequest(op: "hang", args: [:])) }
        }
        #expect(await client.status == .running)
        #expect(worker.launchCount == 1)
        #expect(await client.pendingCount == 1)
        await client.stop()
        await #expect(throws: ProtocolError.self) { _ = try await slow.value }
    }

    // MARK: Per-op timeouts

    @Test func eachOpGetsItsOwnReplyBudget() {
        let timeouts = SimWorkerTimeouts()
        #expect(timeouts.duration(for: "hello") == .seconds(90))
        for op in ["axSet", "axGet", "axStatus"] { #expect(timeouts.duration(for: op) == .seconds(180)) }
        for op in ["touch", "button", "rotate", "orientationSet", "frame", "unknown"] { #expect(timeouts.duration(for: op) == .seconds(30)) }
    }

    @Test func budgetsCoverTheWorkersOwnWorstCase() {
        let timeouts = SimWorkerTimeouts()
        // axSet/axGet on a cold cache: helper compile, then `simctl spawn`.
        #expect(timeouts.axSettings > AXSettingsHelper.compileTimeout + AXSettingsHelper.spawnTimeout)
        // hello: one shared `xcode-select -p`, the AX helper's three `xcrun --show-sdk-*` probes, one bounded fold look.
        #expect(WorkerHello.worstCase == DeveloperDirectory.timeout + SDKIdentity.queryTimeout * 3 + FoldOp.lookLimit
            + PointerOp.limit)
        #expect(timeouts.hello > WorkerHello.worstCase)
        // frame: the worker answers "frame timed out" before the client gives up on it.
        #expect(Duration.milliseconds(SimWorkerTimeouts.maxFrameTimeoutMs) < timeouts.duration(for: "frame"))
        // text: the worker's own deadline for the longest accepted op (every character and key a stroke).
        let deadlines = HIDDeadlines.standard
        #expect(timeouts.duration(for: "text") > deadlines.text + deadlines.keystroke * TextOpArgs.maxStrokes)
        #expect(SimulatorService.maxTextCharacters == TextOpArgs.maxCharacters)
        #expect(SimulatorService.maxTextKeys == TextOpArgs.maxKeys)
        #expect(SimulatorService.textKeys == Set(KeyboardKey.allCases.map(\.rawValue)))
        // uiTree: the whole walk, then one last request's wait.
        #expect(timeouts.duration(for: "uiTree") > .seconds(AXTreeReader.walkBudget) + .seconds(2))
        #expect(timeouts.duration(for: "uiTree") >= .seconds(15))
        // fold: the worker's whole worst case (foldable look, eased sweep, a stalled send, settle).
        #expect(timeouts.duration(for: "fold") > FoldOp.worstCase)
        #expect(timeouts.duration(for: "foldStatus") == timeouts.standard)
        // ringStats: a counter read, the standard budget.
        #expect(timeouts.duration(for: "ringStats") == timeouts.standard)
    }

    @Test func frameTimeoutsAreClampedBelowTheClientBudget() {
        func clamped(_ args: [String: String]) -> [String: String] {
            SimWorkerTimeouts.prepared(SimWorkerRequest(op: "frame", args: args)).args
        }
        let cap = String(SimWorkerTimeouts.maxFrameTimeoutMs)
        #expect(clamped(["timeoutMs": "30000"]) == ["timeoutMs": cap])
        #expect(clamped(["timeoutMs": "999999999999"]) == ["timeoutMs": cap])
        #expect(clamped(["timeoutMs": "1000"]) == ["timeoutMs": "1000"])
        #expect(clamped([:]).isEmpty) // the worker's default (5 s) applies
        #expect(clamped(["timeoutMs": "abc"]) == ["timeoutMs": "abc"]) // left for the worker to refuse
        let touch = SimWorkerRequest(op: "touch", args: ["timeoutMs": "30000"])
        #expect(SimWorkerTimeouts.prepared(touch).args == touch.args)
    }

    private static let pose = #"{"event":"pose","degrees":90,"screen":"inner","angle":180}"#

    @Test func anIdlessEventLineReachesTheHandlerAndIsNotAReply() async throws {
        let worker = try FakeSimWorker(capabilities: ["fold"], events: ["hello": [Self.pose]])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        let box = EventBox()
        await client.setEventHandler { box.add($0) }
        #expect(try await client.capabilities() == ["fold"])
        #expect(box.all == [SimWorkerEvent(event: "pose", degrees: 90, screen: "inner", angle: 180)])
        #expect(await client.pendingCount == 0)
        await client.stop()
    }

    @Test func malformedAndUnknownLinesAreSkippedAndLaterEventsStillArrive() async throws {
        let junk = ["not json", #"{"foo":1}"#, #"{"event":"pose","degrees":"x"}"#, Self.pose]
        let worker = try FakeSimWorker(capabilities: ["fold"], events: ["hello": junk])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        let box = EventBox()
        await client.setEventHandler { box.add($0) }
        _ = try await client.capabilities()
        #expect(box.all.count == 1)
        await client.stop()
    }

    @Test func eventsWithoutAHandlerAreDroppedQuietly() async throws {
        let worker = try FakeSimWorker(capabilities: ["fold"], events: ["hello": [Self.pose, Self.pose]])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        #expect(try await client.capabilities() == ["fold"])
        await client.stop()
    }

    @Test func aWorkerThatNeverEmitsChangesNothing() async throws {
        let worker = try FakeSimWorker(capabilities: ["fold"])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        let box = EventBox()
        await client.setEventHandler { box.add($0) }
        _ = try await client.send(SimWorkerRequest(op: "axSet", args: ["key": "k", "value": "v"]))
        #expect(box.all.isEmpty)
        await client.stop()
    }

    private static let poseEvent = SimWorkerEvent(event: "pose", degrees: 90, screen: "inner", angle: 180)

    @Test func aLineOfTheCurrentChildReachesTheHandlerAndOneAfterStopDoesNot() async throws {
        let worker = try FakeSimWorker(capabilities: ["fold"])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        let box = EventBox()
        await client.setEventHandler { box.add($0) }
        _ = try await client.capabilities()
        let live = await client.generation
        await client.deliverEvent(Self.poseEvent, generation: live)      // the guard lets the current child through
        #expect(box.all.count == 1)
        await client.stop()
        await client.deliverEvent(Self.poseEvent, generation: await client.generation)   // a buffered line read after stop()
        await client.deliverEvent(Self.poseEvent, generation: live)
        #expect(box.all.count == 1)
    }

    @Test func aLineFromAnEarlierChildAfterARelaunchIsDropped() async throws {
        let worker = try FakeSimWorker(capabilities: ["fold"], crashOnOp: "crash")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .milliseconds(10))
        let box = EventBox()
        await client.setEventHandler { box.add($0) }
        _ = try await client.capabilities()
        let old = await client.generation
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        _ = try await client.capabilities()                               // relaunches a new child
        let current = await client.generation
        #expect(current != old)
        await client.deliverEvent(Self.poseEvent, generation: old)
        #expect(box.all.isEmpty)
        await client.deliverEvent(Self.poseEvent, generation: current)
        #expect(box.all.count == 1)
        await client.stop()
    }
}

private final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [SimWorkerEvent] = []
    func add(_ event: SimWorkerEvent) { lock.withLock { events.append(event) } }
    var all: [SimWorkerEvent] { lock.withLock { events } }
}
