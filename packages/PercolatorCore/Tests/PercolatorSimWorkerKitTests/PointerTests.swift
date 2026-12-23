import Foundation
import Testing
import XPC
@testable import PercolatorSimWorkerKit

/// Records what reaches the guest; `fails` refuses every call, `hangs` blocks each until `release()`.
private final class FakePointerSender: PointerSending, @unchecked Sendable {
    enum Call: Equatable { case open, close, send(service: UInt64, bytes: [UInt8]) }
    private let lock = NSLock()
    private var log: [Call] = []
    private let gate = DispatchSemaphore(value: 0)
    private var isPad: Bool
    private var refuses = false
    private let hangs: Bool

    init(available: Bool = true, hangs: Bool = false) {
        isPad = available
        self.hangs = hangs
    }

    /// Without the reports' trailing timestamps.
    var calls: [Call] { lock.withLock { log } }
    func set(available: Bool) { lock.withLock { isPad = available } }
    func set(refuses: Bool) { lock.withLock { self.refuses = refuses } }
    func release() { gate.signal() }

    func isAvailable(udid: String, developerDir: String, frameworks: LoadedFrameworks?) -> Bool { lock.withLock { isPad } }
    func open(udid: String, developerDir: String) throws(HIDError) { try record(.open) }
    func send(_ report: PointerReport, udid: String, developerDir: String) throws(HIDError) {
        try record(.send(service: report.service, bytes: Array(report.bytes.dropLast(8))))
    }
    func close() { lock.withLock { log.append(.close) } }

    private func record(_ call: Call) throws(HIDError) {
        let refused = lock.withLock { log.append(call); return refuses }
        if hangs { gate.wait() }
        if refused { throw .sendFailed("scripted") }
    }
}

/// Bytes the live probe drove iPadOS 27.3 with.
@Suite(.timeLimit(.minutes(1))) struct PointerWireTests {
    private let stamp: UInt64 = 0x0102_0304_0506_0708
    private let stampBytes: [UInt8] = [8, 7, 6, 5, 4, 3, 2, 1]

    @Test func positionBytes() {
        let report = PointerWire.position(x: 0.25, y: 1, buttons: 3, timestamp: stamp)
        #expect(report.service == 0x350)
        #expect(report.bytes == [0x13, 0, 0x40, 0, 0, 0, 0, 1, 0, 3, 0] + stampBytes)
    }

    @Test(arguments: [(nil, 0, 0x351), (.began, 1, 0x350), (.changed, 2, 0x350), (.ended, 4, 0x350)]
        as [(PointerOp.ScrollPhase?, UInt8, UInt64)])
    func scrollBytes(phase: PointerOp.ScrollPhase?, flags: UInt8, service: UInt64) {
        let bytes: [UInt8] = [7, flags, 0, 2, 0xFF] + [0, 0, 2, 0] + [0, 0, 0xFF, 0xFF] + stampBytes
        #expect(PointerWire.scroll(dx: -2, dy: 1, phase: phase, timestamp: stamp) == [PointerReport(service: service, bytes: bytes)])
    }

    /// One report moves 127 points at most: a longer scroll is split, one `began` only.
    @Test func aLongScrollTakesSeveralReports() {
        let reports = PointerWire.scroll(dx: 130, dy: -300, phase: .began, timestamp: 0)
        #expect(reports.map { $0.bytes[1] } == [1, 2, 2])
        #expect(reports.map { Int8(bitPattern: $0.bytes[3]) } == [-127, -3, 0])
        #expect(reports.map { Int8(bitPattern: $0.bytes[4]) } == [127, 127, 46])
        #expect(PointerWire.scroll(dx: 0, dy: 0, phase: .ended, timestamp: 0).count == 1)
    }

    @Test func reportsAndServicesAreAddressed() throws {
        guard case .map(let sent) = PointerWire.message(PointerReport(service: 7, bytes: [1, 2])) else { return #expect(Bool(false)) }
        #expect(sent["featureIdentifier"] == .text("com.apple.coredevice.feature.remote.universalhidservice"))
        #expect(sent["messageType"] == .text("Request"))
        #expect(sent["payload"] == .map(["send": .map(["_0": .bytes(Data([1, 2])), "_1": .unsigned(7)])]))
        for (service, hint) in [(PointerWire.trackpad, "Trackpad"), (PointerWire.mouse, "Mouse")] {
            guard case .map(let message) = PointerWire.create(service), case .map(let payload)? = message["payload"],
                  case .map(let create)? = payload["createService"], case .map(let first)? = create["_0"],
                  case .map(let store)? = first["_CoreDevice_codablePropertyStorage"] else { return #expect(Bool(false)) }
            #expect(store["_ServiceID"] == .map(["uint": .unsigned(service)]))
            #expect(store["DeviceTypeHint"] == .map(["string": .text(hint)]))
            #expect(store["PrimaryUsage"] == .map(["int": .signed(2)]))
        }
    }

    @Test func listsAndSignedNumbersBecomeXPC() throws {
        let object = XPCBridge.object(.map(["list": .list([.signed(-3), .text("a")])]))
        let list = try #require(xpc_dictionary_get_value(object, "list"))
        #expect(xpc_array_get_count(list) == 2)
        #expect(xpc_array_get_int64(list, 0) == -3)
        #expect(xpc_array_get_string(list, 1).map { String(cString: $0) } == "a")
    }

    @Test func aRefusalSaysWhy() {
        #expect(GuestHIDLink.failure(in: XPCBridge.object(.map(["serviceID": .unsigned(1)]))) == nil)
        let why = XPCValue.map(["errorContainer": .map(["userInfo": .map(["NSLocalizedDescription": .text("no usage")])])])
        #expect(GuestHIDLink.failure(in: XPCBridge.object(why)) == "no usage")
        #expect(GuestHIDLink.failure(in: XPCBridge.object(.map(["errorContainer": .map([:])]))) == "dtuhidd refused the request")
        #expect(GuestHIDLink.failure(in: xpc_null_create()) == "dtuhidd connection interrupted")
    }
}

@Suite(.timeLimit(.minutes(1))) struct PointerOpTests {
    private func table(_ sender: FakePointerSender, limit: Duration = .seconds(30)) -> WorkerOpTable {
        WorkerOpTable(developerDir: "/dev", loader: { nil }).withPointer(sender, udid: hidUDID, limit: limit)
    }

    private func run(_ ops: WorkerOpTable, _ args: [String: String]) async -> WorkerReply {
        await ops.handle(WorkerRequest(id: 1, op: "pointer", udid: hidUDID, args: args))
    }

    private func position(_ x: Double, _ y: Double, _ buttons: UInt8) -> FakePointerSender.Call {
        .send(service: PointerWire.trackpad, bytes: Array(PointerWire.position(x: x, y: y, buttons: buttons, timestamp: 0).bytes.dropLast(8)))
    }

    /// Every report carries the place and the held buttons; a new `begin` starts with none held.
    @Test func eventsBecomeReports() async {
        let sender = FakePointerSender()
        let ops = table(sender)
        for args in [["kind": "begin"], ["kind": "move", "x": "0.25", "y": "0.5"], ["kind": "buttons", "buttons": "1"],
                     ["kind": "move", "x": "0.5", "y": "0.5"], ["kind": "buttons", "buttons": "3"],
                     ["kind": "scroll", "dx": "0", "dy": "4"], ["kind": "scroll", "dx": "0", "dy": "4", "phase": "changed"],
                     ["kind": "end"], ["kind": "begin"], ["kind": "move", "x": "0", "y": "1"]] {
            #expect(await run(ops, args) == .success(1))
        }
        func scroll(_ phase: PointerOp.ScrollPhase?) -> FakePointerSender.Call {
            let report = PointerWire.scroll(dx: 0, dy: 4, phase: phase, timestamp: 0)[0]
            return .send(service: report.service, bytes: Array(report.bytes.dropLast(8)))
        }
        #expect(sender.calls == [.open, position(0.25, 0.5, 0), position(0.25, 0.5, 1), position(0.5, 0.5, 1), position(0.5, 0.5, 3),
                                 scroll(nil), scroll(.changed), .close, .open, position(0, 1, 0)])
    }

    /// Slow trackpad movement comes in fractions: they add up, the scroll begins with its first whole point, and one that
    /// never got there is not sent at all.
    @Test func scrollFractionsAddUp() async {
        let sender = FakePointerSender()
        let ops = table(sender)
        _ = await run(ops, ["kind": "begin"])
        for (dy, phase) in [("0.4", "began"), ("0.4", "changed"), ("0.4", "changed"), ("-1.4", "changed"), ("-0.9", "ended"),
                            ("0.4", "began"), ("0", "ended")] {
            _ = await run(ops, ["kind": "scroll", "dx": "0", "dy": dy, "phase": phase])
        }
        let sent = sender.calls.compactMap { call -> [Int]? in
            if case .send(_, let bytes) = call { [Int(bytes[1]), Int(Int8(bitPattern: bytes[4]))] } else { nil }
        }
        #expect(sent == [[1, -1], [2, 1], [4, 1]])
    }

    /// A relaunched worker, a refused `begin` and an ended pointer all refuse events; `end` always goes through.
    @Test func withoutAPointerEventsAreRefused() async {
        let sender = FakePointerSender()
        let ops = table(sender)
        let refused = WorkerReply.failure(1, "hid unavailable: the pointer was not started")
        let events = [["kind": "move", "x": "1", "y": "1"], ["kind": "scroll", "dx": "1", "dy": "1"], ["kind": "buttons", "buttons": "1"]]
        for event in events { #expect(await run(ops, event) == refused) }
        sender.set(refuses: true)
        #expect(await run(ops, ["kind": "begin"]).ok == false)
        sender.set(refuses: false)
        for event in events { #expect(await run(ops, event) == refused) }
        #expect(await run(ops, ["kind": "end"]) == .success(1))
        for event in events { #expect(await run(ops, event) == refused) }
        #expect(sender.calls == [.open, .close])
    }

    @Test(arguments: [
        [:], ["kind": "spin"], ["kind": "move"], ["kind": "move", "x": "nan", "y": "0"], ["kind": "move", "x": "0", "y": "1.1"],
        ["kind": "move", "x": "-0.1", "y": "0"], ["kind": "scroll", "dx": "10001", "dy": "0"], ["kind": "scroll", "dx": "0", "dy": "inf"],
        ["kind": "scroll", "dx": "0", "dy": "0", "phase": "momentum"], ["kind": "buttons"], ["kind": "buttons", "buttons": "4"],
        ["kind": "buttons", "buttons": "-1"],
    ] as [[String: String]])
    func badArgumentsAreRefused(_ args: [String: String]) async {
        let sender = FakePointerSender()
        let reply = await run(table(sender), args)
        #expect(!reply.ok && reply.message?.hasPrefix("invalid ") == true)
        #expect(sender.calls.isEmpty)
    }

    @Test func helloAdvertisesPointerOnlyWhereTheDeviceHasOne() async {
        let with = await table(FakePointerSender()).handle(WorkerRequest(id: 1, op: "hello"))
        #expect(with.result?["capabilities"] == "pointer")
        #expect(with.result?["reason.pointer"] == nil)
        let without = table(FakePointerSender(available: false))
        let hello = await without.handle(WorkerRequest(id: 1, op: "hello"))
        #expect(hello.result?["capabilities"] == "")
        #expect(hello.result?["reason.pointer"] == PointerOp.unavailableReason)
        #expect(await run(without, ["kind": "begin"]) == .failure(1, "pointer unavailable"))
    }

    /// A later `hello` that can't look the device up leaves a live pointer its events, `end` above all.
    @Test func aFailedLaterLookKeepsThePointer() async {
        let sender = FakePointerSender()
        let ops = table(sender)
        _ = await ops.handle(WorkerRequest(id: 1, op: "hello"))
        _ = await run(ops, ["kind": "begin"])
        sender.set(available: false)
        let hello = await ops.handle(WorkerRequest(id: 1, op: "hello"))
        #expect(hello.result?["capabilities"] == "pointer")
        #expect(await run(ops, ["kind": "end"]) == .success(1))
        #expect(sender.calls.last == .close)
    }

    @Test func aHungSendTimesOut() async {
        let sender = FakePointerSender(hangs: true)
        #expect(await run(table(sender, limit: .milliseconds(50)), ["kind": "begin"]) == .failure(1, "hid timed out"))
        sender.release()
    }
}
