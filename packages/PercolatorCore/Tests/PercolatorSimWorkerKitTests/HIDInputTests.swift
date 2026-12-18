import CoreGraphics
import Foundation
import Testing
@testable import PercolatorSimWorkerKit

/// A transport with its own serial delivery queue, like the live one: `submit` order = delivery order, and each
/// delivery first asks the ticket (`claim`), dropping what its caller abandoned. `stall(_:)` makes the next N claimed
/// deliveries block the queue until `openGate()`; `delay` holds every delivery; `failing` scripts send errors.
final class FakeTransport: HIDTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "test.fake-hid")
    private let gate = DispatchSemaphore(value: 0)
    private var log: [HIDEvent] = []
    private var stalls = 0
    private var blocked = 0
    private var open = false
    let failing: @Sendable (HIDEvent) -> Bool
    let delay: Duration?

    init(failing: @escaping @Sendable (HIDEvent) -> Bool = { _ in false }, delay: Duration? = nil) {
        self.failing = failing
        self.delay = delay
    }

    var events: [HIDEvent] { lock.withLock { log } }

    func stall(_ count: Int = 1) { lock.withLock { stalls += count; open = false } }

    func openGate() {
        let waiting = lock.withLock { open = true; stalls = 0; return blocked }
        for _ in 0..<waiting { gate.signal() }
    }

    func submit(_ event: HIDEvent, ticket: HIDTicket, done: @escaping @Sendable (HIDError?) -> Void) {
        queue.async { [self] in
            guard ticket.claim() else { return }
            let holds = lock.withLock {
                log.append(event)
                guard stalls > 0, !open else { return false }
                stalls -= 1
                blocked += 1
                return true
            }
            if holds {
                gate.wait()
                lock.withLock { blocked -= 1 }
            }
            if let delay { Thread.sleep(forTimeInterval: Double(delay.components.attoseconds) / 1e18 + Double(delay.components.seconds)) }
            done(failing(event) ? .sendFailed("scripted") : nil)
        }
    }
}

final class FakeHIDProvider: HIDTransportProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var makes = 0
    let hid: Bool
    let rotation: Bool
    let keyboard: Bool
    let transport: FakeTransport
    let makeError: HIDError?

    init(hid: Bool = true, rotation: Bool = true, keyboard: Bool = true, transport: FakeTransport = FakeTransport(),
         makeError: HIDError? = nil) {
        self.hid = hid
        self.rotation = rotation
        self.keyboard = keyboard
        self.transport = transport
        self.makeError = makeError
    }

    var madeCount: Int { lock.withLock { makes } }

    func isHIDAvailable(_ frameworks: LoadedFrameworks?) -> Bool { hid }
    func isRotationAvailable(_ frameworks: LoadedFrameworks?) -> Bool { rotation }
    func isKeyboardAvailable(_ frameworks: LoadedFrameworks?) -> Bool { hid && keyboard }

    func makeTransport(udid: String, developerDir: String) async throws -> any HIDTransport {
        lock.withLock { makes += 1 }
        if let makeError { throw makeError }
        return transport
    }
}

let hidUDID = "29538E17-8269-4C7D-8A36-EB05753DA1A2"

private func deadlines(_ all: Duration) -> HIDDeadlines { HIDDeadlines(touch: all, button: all, rotate: all) }

private func table(_ provider: FakeHIDProvider, deadlines: HIDDeadlines = deadlines(.seconds(2))) -> WorkerOpTable {
    WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider, deadlines: deadlines)
}

private func request(_ id: Int, _ op: String, _ args: [String: String]) -> WorkerRequest {
    WorkerRequest(id: id, op: op, udid: hidUDID, args: args)
}

private func touch(_ id: Int, _ phase: String, _ x: String, _ y: String, pointer: String? = nil) -> WorkerRequest {
    var args = ["phase": phase, "x": x, "y": y]
    if let pointer { args["pointer"] = pointer }
    return request(id, "touch", args)
}

/// Polls `condition` (test-side only) until true (no deadline: the test's time limit bounds it).
private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    await waitFor(condition)
}

private func close(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9 }

@Suite(.timeLimit(.minutes(1))) struct CoordinateMapperTests {
    private let size = CGSize(width: 100, height: 200)

    /// (displayed x, y) → portrait screen point, per orientation: corners and centre.
    @Test(arguments: [
        (DeviceOrientation.portrait, 0.0, 0.0, CGPoint(x: 0, y: 0)),
        (.portrait, 1.0, 1.0, CGPoint(x: 100, y: 200)),
        (.portrait, 1.0, 0.0, CGPoint(x: 100, y: 0)),
        (.portrait, 0.5, 0.5, CGPoint(x: 50, y: 100)),
        (.portraitUpsideDown, 0.0, 0.0, CGPoint(x: 100, y: 200)),
        (.portraitUpsideDown, 1.0, 0.0, CGPoint(x: 0, y: 200)),
        (.portraitUpsideDown, 0.5, 0.5, CGPoint(x: 50, y: 100)),
        // Device turned clockwise (home on the displayed left): displayed top-left is the portrait bottom-left.
        (.landscapeRight, 0.0, 0.0, CGPoint(x: 0, y: 200)),
        (.landscapeRight, 1.0, 0.0, CGPoint(x: 0, y: 0)),
        (.landscapeRight, 0.0, 1.0, CGPoint(x: 100, y: 200)),
        (.landscapeRight, 0.5, 0.5, CGPoint(x: 50, y: 100)),
        // Device turned counter-clockwise (home on the displayed right): displayed top-left is the portrait top-right.
        (.landscapeLeft, 0.0, 0.0, CGPoint(x: 100, y: 0)),
        (.landscapeLeft, 1.0, 0.0, CGPoint(x: 100, y: 200)),
        (.landscapeLeft, 0.0, 1.0, CGPoint(x: 0, y: 0)),
        (.landscapeLeft, 0.5, 0.5, CGPoint(x: 50, y: 100)),
    ])
    func mapsDisplayedToPortrait(orientation: DeviceOrientation, x: Double, y: Double, expected: CGPoint) {
        #expect(close(CoordinateMapper.map(x: x, y: y, orientation: orientation, screenSize: size), expected))
    }

    /// The verified spike point: Purple orientation 4 (landscapeRight), displayed (0.60, 0.594) → portrait (0.594, 0.40).
    @Test func spikeVerifiedLandscapePoint() {
        let point = CoordinateMapper.map(x: 0.60, y: 0.594, orientation: .landscapeRight, screenSize: CGSize(width: 1, height: 1))
        #expect(close(point, CGPoint(x: 0.594, y: 0.40)))
    }
}

@Suite(.timeLimit(.minutes(1))) struct DeviceOrientationTests {
    @Test func rotateRightCyclesClockwiseAndWraps() {
        var orientation = DeviceOrientation.portrait
        var seen: [Int] = []
        for _ in 0..<5 {
            orientation = orientation.rotated(.right)
            seen.append(orientation.degrees)
        }
        #expect(seen == [90, 180, 270, 0, 90])
    }

    @Test func rotateLeftCyclesCounterClockwiseAndWraps() {
        #expect(DeviceOrientation.portrait.rotated(.left) == .landscapeLeft)
        #expect(DeviceOrientation.landscapeLeft.rotated(.left) == .portraitUpsideDown)
        #expect(DeviceOrientation.portraitUpsideDown.rotated(.left) == .landscapeRight)
        #expect(DeviceOrientation.landscapeRight.rotated(.left) == .portrait)
    }

    /// GSEvent orientation values = UIDeviceOrientation raw values (landscapeRight = 4 verified live).
    @Test func purpleValues() {
        #expect(DeviceOrientation.allCases.map(\.purpleValue) == [1, 4, 2, 3])
    }
}

@Suite(.timeLimit(.minutes(1))) struct HIDDeadlineTests {
    @Test func standardDeadlinesPerKind() {
        let standard = HIDDeadlines.standard
        #expect(standard.timeout(for: .touch(.down, x: 0, y: 0, pointer: 0)) == .seconds(3))
        #expect(standard.timeout(for: .touch(.up, x: 0, y: 0, pointer: 0)) == .seconds(3))
        #expect(standard.timeout(for: .button(.home)) == .seconds(8))
        #expect(standard.timeout(for: .button(.lock)) == .seconds(8))
        #expect(standard.timeout(for: .orientation(.portrait)) == .seconds(3))
    }

    /// Same slow transport: the touch deadline expires, the longer button deadline does not.
    @Test func buttonUsesItsOwnLongerDeadline() async {
        let provider = FakeHIDProvider(transport: FakeTransport(delay: .milliseconds(300)))
        let ops = table(provider, deadlines: HIDDeadlines(touch: .milliseconds(50), button: .seconds(4), rotate: .milliseconds(50)))
        #expect(await ops.handle(touch(1, "move", "0.5", "0.5")).message == "hid timed out")
        let press = await ops.handle(request(2, "button", ["name": "home"]))
        #expect(press.ok, "\(press.message ?? "")")
    }
}

@Suite(.timeLimit(.minutes(1))) struct HIDOpTests {
    @Test func touchPhasesSendMappedEventsInOrder() async {
        let provider = FakeHIDProvider()
        let ops = table(provider)
        for (id, phase) in ["down", "move", "up", "cancel"].enumerated() {
            let reply = await ops.handle(touch(id, phase, "0.250000", "0.750000"))
            #expect(reply.ok, "\(phase): \(reply.message ?? "")")
        }
        #expect(provider.transport.events == [
            .touch(.down, x: 0.25, y: 0.75, pointer: 0),
            .touch(.move, x: 0.25, y: 0.75, pointer: 0),
            .touch(.up, x: 0.25, y: 0.75, pointer: 0),
            .touch(.cancel, x: 0.25, y: 0.75, pointer: 0),
        ])
        #expect(provider.madeCount == 1)
    }

    @Test(arguments: [
        ("nan", "0.5"), ("0.5", "NaN"), ("inf", "0.5"), ("-0.000001", "0.5"), ("0.5", "1.000001"), ("", "0.5"), ("abc", "0.5"),
    ])
    func outOfRangeOrNaNRejectedWithNoEvent(x: String, y: String) async {
        let provider = FakeHIDProvider()
        let reply = await table(provider).handle(touch(1, "down", x, y))
        #expect(!reply.ok)
        #expect(reply.message == "invalid coordinates")
        #expect(provider.transport.events.isEmpty)
    }

    @Test func missingCoordinatesRejected() async {
        let provider = FakeHIDProvider()
        let reply = await table(provider).handle(request(1, "touch", ["phase": "down"]))
        #expect(reply.message == "invalid coordinates")
        #expect(provider.transport.events.isEmpty)
    }

    @Test func unknownPhaseRejected() async {
        let provider = FakeHIDProvider()
        let reply = await table(provider).handle(touch(1, "hover", "0.5", "0.5"))
        #expect(!reply.ok)
        #expect(reply.message == "invalid phase")
        #expect(provider.transport.events.isEmpty)
    }

    @Test func pointerValidation() async {
        let provider = FakeHIDProvider()
        let ops = table(provider)
        #expect(await ops.handle(touch(1, "move", "0.5", "0.5", pointer: "0")).ok)
        let multi = await ops.handle(touch(2, "down", "0.5", "0.5", pointer: "1"))
        #expect(multi.message == "multi-touch not supported")
        for bad in ["-1", "x", "10"] {
            let reply = await ops.handle(touch(3, "down", "0.5", "0.5", pointer: bad))
            #expect(reply.message == "invalid pointer", "\(bad)")
        }
        #expect(provider.transport.events.count == 1)
    }

    @Test func upAfterFailedMoveIsStillDelivered() async {
        let transport = FakeTransport(failing: { event in
            if case .touch(.move, _, _, _) = event { return true }
            return false
        })
        let provider = FakeHIDProvider(transport: transport)
        let ops = table(provider)
        #expect(await ops.handle(touch(1, "down", "0.5", "0.5")).ok)
        let move = await ops.handle(touch(2, "move", "0.6", "0.5"))
        #expect(!move.ok)
        #expect(move.message == "hid send failed: scripted")
        #expect(await ops.handle(touch(3, "up", "0.6", "0.5")).ok)
        #expect(transport.events.last == .touch(.up, x: 0.6, y: 0.5, pointer: 0))
    }

    @Test func buttons() async {
        let provider = FakeHIDProvider()
        let ops = table(provider)
        #expect(await ops.handle(request(1, "button", ["name": "home"])).ok)
        #expect(await ops.handle(request(2, "button", ["name": "lock"])).ok)
        let bad = await ops.handle(request(3, "button", ["name": "siri"]))
        #expect(bad.message == "invalid button")
        #expect(await ops.handle(request(4, "button", ["name": "volumeUp"])).ok)
        #expect(await ops.handle(request(5, "button", ["name": "volumeDown"])).ok)
        #expect(provider.transport.events == [.button(.home), .button(.lock), .button(.volumeUp), .button(.volumeDown)])
    }

    @Test func rotateCyclesAndRemapsLaterTouches() async {
        let provider = FakeHIDProvider()
        let ops = table(provider)
        var degrees: [String] = []
        for id in 0..<4 {
            let reply = await ops.handle(request(id, "rotate", ["direction": "right"]))
            degrees.append(reply.result?["degrees"] ?? "?")
        }
        #expect(degrees == ["90", "180", "270", "0"])
        let reply = await ops.handle(request(9, "rotate", ["direction": "right"]))
        #expect(reply.result?["orientation"] == "landscapeRight")
        // Single screen: the picture is the device rotation.
        #expect(reply.result?["deviceDegrees"] == "90")
        #expect(await ops.handle(touch(10, "down", "0.600000", "0.594000")).ok)
        guard case let .touch(_, x, y, _) = provider.transport.events.last else {
            Issue.record("no touch")
            return
        }
        #expect(abs(x - 0.594) < 1e-9 && abs(y - 0.40) < 1e-9)
        #expect(provider.transport.events.prefix(5) == [
            .orientation(.landscapeRight), .orientation(.portraitUpsideDown), .orientation(.landscapeLeft),
            .orientation(.portrait), .orientation(.landscapeRight),
        ])
    }

    @Test func failedRotateKeepsOrientation() async {
        let transport = FakeTransport(failing: { $0 == .orientation(.landscapeRight) })
        let ops = table(FakeHIDProvider(transport: transport))
        #expect(!(await ops.handle(request(1, "rotate", ["direction": "right"]))).ok)
        let left = await ops.handle(request(2, "rotate", ["direction": "left"]))
        #expect(left.result?["orientation"] == "landscapeLeft")
        let bad = await ops.handle(request(3, "rotate", ["direction": "up"]))
        #expect(bad.message == "invalid direction")
    }

    /// Concurrent rotates each compute their target at their turn: four rights = four distinct quarter turns.
    @Test func concurrentRotatesAreSerialised() async {
        let provider = FakeHIDProvider(transport: FakeTransport(delay: .milliseconds(20)))
        let ops = table(provider)
        let degrees = await withTaskGroup(of: String.self) { group in
            for id in 0..<4 {
                group.addTask { await ops.handle(request(id, "rotate", ["direction": "right"])).result?["degrees"] ?? "?" }
            }
            return await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(degrees == ["90", "180", "270", "0"])
        #expect(provider.transport.events == [
            .orientation(.landscapeRight), .orientation(.portraitUpsideDown), .orientation(.landscapeLeft), .orientation(.portrait),
        ])
        let hello = await ops.handle(WorkerRequest(id: 9, op: "hello"))
        #expect(hello.result?["orientation"] == "portrait")
    }

    @Test func orientationSetSendsTheAbsoluteValueAndIsReportedByHello() async {
        let provider = FakeHIDProvider()
        let ops = table(provider)
        #expect(await ops.handle(WorkerRequest(id: 1, op: "hello")).result?["orientation"] == "portrait")
        let set = await ops.handle(request(2, "orientationSet", ["value": "landscapeLeft"]))
        #expect(set.result == ["orientation": "landscapeLeft", "degrees": "270", "deviceDegrees": "270"])
        #expect(await ops.handle(WorkerRequest(id: 3, op: "hello")).result?["orientation"] == "landscapeLeft")
        // Re-applying the same value still sends it (the daemon re-applies after a worker restart).
        #expect(await ops.handle(request(4, "orientationSet", ["value": "landscapeLeft"])).ok)
        #expect(await ops.handle(request(5, "rotate", ["direction": "right"])).result?["orientation"] == "portrait")
        #expect(provider.transport.events == [.orientation(.landscapeLeft), .orientation(.landscapeLeft), .orientation(.portrait)])
    }

    @Test func orientationSetValidationAndFailure() async {
        let transport = FakeTransport(failing: { $0 == .orientation(.portraitUpsideDown) })
        let ops = table(FakeHIDProvider(transport: transport))
        for bad in ["up", "", "Portrait"] {
            #expect(await ops.handle(request(1, "orientationSet", ["value": bad])).message == "invalid orientation")
        }
        #expect(await ops.handle(request(2, "orientationSet", [:])).message == "invalid orientation")
        #expect(await ops.handle(request(3, "orientationSet", ["value": "landscapeRight"])).ok)
        #expect(!(await ops.handle(request(4, "orientationSet", ["value": "portraitUpsideDown"]))).ok)
        #expect(await ops.handle(WorkerRequest(id: 5, op: "hello")).result?["orientation"] == "landscapeRight")
        #expect(transport.events.count == 2)
    }

    @Test func missingCapabilitiesFailWithoutTouchingTheTransport() async {
        let provider = FakeHIDProvider(hid: false, rotation: false)
        let ops = table(provider)
        #expect(await ops.handle(touch(1, "down", "0.5", "0.5")).message == "hid unavailable")
        #expect(await ops.handle(request(2, "button", ["name": "home"])).message == "hid unavailable")
        #expect(await ops.handle(request(3, "rotate", ["direction": "left"])).message == "rotation unavailable")
        #expect(await ops.handle(request(4, "orientationSet", ["value": "portrait"])).message == "rotation unavailable")
        #expect(provider.madeCount == 0)
        let hello = await ops.handle(WorkerRequest(id: 5, op: "hello"))
        #expect(hello.result?["capabilities"] == "")
    }

    @Test func helloAdvertisesHIDAndRotation() async {
        let hello = await table(FakeHIDProvider()).handle(WorkerRequest(id: 1, op: "hello"))
        #expect(hello.result?["capabilities"] == "hid,keyboard,rotation")
        #expect(hello.result?["orientation"] == "portrait")
    }

    @Test func failedMakeIsReportedAndRetried() async {
        let provider = FakeHIDProvider(makeError: .unavailable("no device"))
        let ops = table(provider)
        #expect(await ops.handle(touch(1, "down", "0.5", "0.5")).message == "hid unavailable: no device")
        _ = await ops.handle(touch(2, "down", "0.5", "0.5"))
        #expect(provider.madeCount == 2)
    }

    @Test func hungSendTimesOutAndTheNextOpIsDeliveredOnceItClears() async {
        let transport = FakeTransport()
        let ops = table(FakeHIDProvider(transport: transport), deadlines: deadlines(.milliseconds(50)))
        transport.stall()
        let started = ContinuousClock.now
        #expect(await ops.handle(request(1, "button", ["name": "home"])).message == "hid timed out")
        #expect(ContinuousClock.now - started < TestTiming.prompt, "the stalled send never ends on its own")
        transport.openGate()
        let next = await ops.handle(request(2, "button", ["name": "lock"]))
        #expect(next.ok, "\(next.message ?? "")")
        #expect(transport.events == [.button(.home), .button(.lock)])
    }

    @Test func cancelledRequestRepliesCancelled() async {
        let transport = FakeTransport()
        let ops = table(FakeHIDProvider(transport: transport), deadlines: deadlines(.seconds(30)))
        transport.stall()
        let task = Task { await ops.handle(request(1, "button", ["name": "home"])) }
        #expect(await eventually { transport.events.count == 1 })
        task.cancel()
        #expect(await task.value.message == "cancelled")
        transport.openGate()
    }
}

/// Ordering and abandonment: what reaches the transport after timeouts, cancels and pipelined callers.
@Suite(.timeLimit(.minutes(1))) struct HIDDeliveryTests {
    @Test func pipelinedOpsReachTheTransportInArrivalOrder() async throws {
        let transport = FakeTransport()
        let controller = HIDController(provider: FakeHIDProvider(transport: transport), developerDir: LazyString { "/dev" },
                                       deadlines: deadlines(.seconds(5)))
        transport.stall()
        let down = Task { try await controller.touch(udid: hidUDID, phase: .down, x: 0.5, y: 0.25) }
        #expect(await eventually { transport.events.count == 1 })
        let move = Task { try await controller.touch(udid: hidUDID, phase: .move, x: 0.6, y: 0.25) }
        #expect(await eventually { await controller.queuedOps == 1 })
        let up = Task { try await controller.touch(udid: hidUDID, phase: .up, x: 0.7, y: 0.25) }
        #expect(await eventually { await controller.queuedOps == 2 })
        transport.openGate()
        try await down.value
        try await move.value
        try await up.value
        #expect(transport.events == [
            .touch(.down, x: 0.5, y: 0.25, pointer: 0), .touch(.move, x: 0.6, y: 0.25, pointer: 0),
            .touch(.up, x: 0.7, y: 0.25, pointer: 0),
        ])
    }

    @Test func abandonedMoveIsNeverDeliveredAndLaterOpsAre() async {
        let transport = FakeTransport()
        let ops = table(FakeHIDProvider(transport: transport), deadlines: deadlines(.milliseconds(100)))
        #expect(await ops.handle(touch(1, "down", "0.5", "0.25")).ok)
        transport.stall()
        #expect(await ops.handle(touch(2, "move", "0.6", "0.25")).message == "hid timed out") // delivered, stalled
        #expect(await ops.handle(touch(3, "move", "0.7", "0.25")).message == "hid timed out") // queued behind: dropped
        transport.openGate()
        #expect(await ops.handle(touch(4, "up", "0.8", "0.25")).ok)
        #expect(transport.events == [
            .touch(.down, x: 0.5, y: 0.25, pointer: 0), .touch(.move, x: 0.6, y: 0.25, pointer: 0),
            .touch(.up, x: 0.8, y: 0.25, pointer: 0),
        ])
    }

    @Test func upAfterADeliveredDownIsNeverDropped() async {
        let transport = FakeTransport()
        let ops = table(FakeHIDProvider(transport: transport), deadlines: deadlines(.milliseconds(100)))
        #expect(await ops.handle(touch(1, "down", "0.5", "0.25")).ok)
        transport.stall()
        #expect(await ops.handle(request(2, "button", ["name": "home"])).message == "hid timed out")
        #expect(await ops.handle(touch(3, "up", "0.5", "0.25")).message == "hid timed out") // abandoned, still owed
        transport.openGate()
        #expect(await eventually { transport.events.count == 3 })
        #expect(transport.events == [
            .touch(.down, x: 0.5, y: 0.25, pointer: 0), .button(.home), .touch(.up, x: 0.5, y: 0.25, pointer: 0),
        ])
    }

    @Test func timedOutDownThatWasDeliveredIsReleased() async {
        let transport = FakeTransport()
        let ops = table(FakeHIDProvider(transport: transport), deadlines: deadlines(.milliseconds(100)))
        transport.stall()
        #expect(await ops.handle(touch(1, "down", "0.5", "0.25")).message == "hid timed out")
        transport.openGate()
        #expect(await eventually { transport.events.count == 2 })
        #expect(transport.events == [.touch(.down, x: 0.5, y: 0.25, pointer: 0), .touch(.up, x: 0.5, y: 0.25, pointer: 0)])
        // The release cleared the held touch: a new down is sent alone.
        #expect(await ops.handle(touch(2, "down", "0.1", "0.25")).ok)
        #expect(transport.events.count == 3)
    }

    @Test func timedOutDownThatWasNeverDeliveredSendsNoRelease() async {
        let transport = FakeTransport()
        let ops = table(FakeHIDProvider(transport: transport), deadlines: deadlines(.milliseconds(100)))
        transport.stall()
        #expect(await ops.handle(request(1, "button", ["name": "home"])).message == "hid timed out")
        #expect(await ops.handle(touch(2, "down", "0.5", "0.25")).message == "hid timed out") // queued: dropped
        transport.openGate()
        #expect(await ops.handle(request(3, "button", ["name": "lock"])).ok)
        #expect(transport.events == [.button(.home), .button(.lock)])
    }

    private func textDeadlines(_ text: Duration) -> HIDDeadlines {
        HIDDeadlines(touch: .milliseconds(100), button: .milliseconds(100), rotate: .milliseconds(100), text: text,
                     keystroke: .zero)
    }

    @Test func timedOutKeysBehindAStalledEventAreDroppedWhole() async {
        let transport = FakeTransport()
        let ops = table(FakeHIDProvider(transport: transport), deadlines: textDeadlines(.milliseconds(100)))
        #expect(await ops.handle(touch(1, "down", "0.5", "0.25")).ok)
        transport.stall()
        #expect(await ops.handle(touch(2, "move", "0.6", "0.25")).message == "hid timed out") // delivered, stalled
        #expect(await ops.handle(request(3, "text", ["text": "Hi"])).message == "hid timed out") // queued: dropped
        transport.openGate()
        #expect(await ops.handle(touch(4, "up", "0.8", "0.25")).ok)
        #expect(transport.events == [
            .touch(.down, x: 0.5, y: 0.25, pointer: 0), .touch(.move, x: 0.6, y: 0.25, pointer: 0),
            .touch(.up, x: 0.8, y: 0.25, pointer: 0),
        ])
    }

    @Test func cancelledKeysBehindAStalledEventAreDroppedWhole() async {
        let transport = FakeTransport()
        // Every deadline long: a 100 ms button deadline let the stalled op time out and pass its turn before `typing`
        // queued on a slow runner, so `queuedOps == 1` was never observed.
        let controller = HIDController(provider: FakeHIDProvider(transport: transport), developerDir: LazyString { "/dev" },
                                       deadlines: HIDDeadlines(touch: .seconds(30), button: .seconds(30), rotate: .seconds(30),
                                                               text: .seconds(30), keystroke: .zero))
        transport.stall()
        let stalled = Task { try await controller.button(udid: hidUDID, .home) }
        #expect(await eventually { transport.events.count == 1 })
        let typing = Task { try await controller.type(udid: hidUDID, [KeyStroke(usage: 4)]) }
        #expect(await eventually { await controller.queuedOps == 1 })
        typing.cancel()
        _ = await typing.result
        stalled.cancel()
        _ = await stalled.result
        transport.openGate()
        try? await controller.button(udid: hidUDID, .lock)
        #expect(transport.events == [.button(.home), .button(.lock)])
    }

    @Test func downWhileATouchIsHeldReleasesItFirst() async {
        let transport = FakeTransport()
        let ops = table(FakeHIDProvider(transport: transport))
        #expect(await ops.handle(touch(1, "down", "0.5", "0.25")).ok)
        #expect(await ops.handle(touch(2, "down", "0.25", "0.25")).ok)
        #expect(transport.events == [
            .touch(.down, x: 0.5, y: 0.25, pointer: 0), .touch(.up, x: 0.5, y: 0.25, pointer: 0),
            .touch(.down, x: 0.25, y: 0.25, pointer: 0),
        ])
    }
}
