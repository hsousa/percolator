import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SimulatorPointerTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private let a = UUID()
    private let b = UUID()

    private func make(_ worker: StubWorker = StubWorker(capabilities: ["hid", "pointer"])) async throws -> (SimulatorService, StubWorker) {
        let service = SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose)
        for holder in [a, b] { _ = try await service.attach(device, holder: holder, wantsRing: false) }
        return (service, worker)
    }

    private var device: SimulatorDeviceParams { SimulatorDeviceParams(sessionID: session, udid: "A1") }

    private func batch(_ events: SimulatorPointerEvent...) -> SimulatorPointerParams {
        SimulatorPointerParams(sessionID: session, udid: "A1", events: events)
    }

    private func sent(_ worker: StubWorker) async -> [[String: String]] {
        await worker.requests.filter { $0.op == "pointer" }.map(\.args)
    }

    @Test func eventsReachTheWorkerInOrder() async throws {
        let (service, worker) = try await make()
        try await service.pointer(batch(.begin, .move(x: 0.25, y: 1), .buttons(1), .scroll(dx: 0, dy: 3),
                                        .scroll(dx: 1.5, dy: -2, phase: .began), .end), connection: a)
        #expect(await sent(worker) == [
            ["kind": "begin"], ["kind": "move", "x": "0.250000", "y": "1.000000"], ["kind": "buttons", "buttons": "1"],
            ["kind": "scroll", "dx": "0.000", "dy": "3.000"],
            ["kind": "scroll", "dx": "1.500", "dy": "-2.000", "phase": "began"], ["kind": "end"],
        ])
        await service.shutdownAll()
    }

    @Test func badEventsAreRefusedWhole() async throws {
        let (service, worker) = try await make()
        let bad = [SimulatorPointerEvent(kind: .move, x: 1), .move(x: .nan, y: 0), .move(x: 0, y: 1.01), .move(x: -0.01, y: 0),
                   .scroll(dx: 0, dy: 10_001),
                   .buttons(4), .buttons(-1), SimulatorPointerEvent(kind: .buttons)]
        for event in bad {
            await #expect(throws: ProtocolError.self) { try await service.pointer(batch(.begin, event), connection: a) }
        }
        let many = SimulatorPointerParams(sessionID: session, udid: "A1", events: Array(repeating: .begin, count: 65))
        await #expect(throws: ProtocolError.self) { try await service.pointer(many, connection: a) }
        await #expect(throws: ProtocolError.self) { try await service.pointer(batch(.begin), connection: UUID()) }
        #expect(await sent(worker).isEmpty)
        await service.shutdownAll()
    }

    @Test func aRefusedBatchEndsTheOwnersPointerOnly() async throws {
        let (service, worker) = try await make()
        try await service.pointer(batch(.begin, .buttons(1)), connection: a)
        await #expect(throws: ProtocolError.self) { try await service.pointer(batch(.buttons(9)), connection: b) }
        try await service.pointer(batch(.buttons(0)), connection: a)
        await #expect(throws: ProtocolError.self) { try await service.pointer(batch(.scroll(dx: 0, dy: 10_001)), connection: a) }
        #expect(await waitFor { await sent(worker).last == ["kind": "end"] })
        #expect(await sent(worker).map { $0["kind"] } == ["begin", "buttons", "buttons", "end"])
        await service.shutdownAll()
    }

    @Test func aLaterBeginTakesThePointerOver() async throws {
        let (service, worker) = try await make()
        try await service.pointer(batch(.begin), connection: a)
        try await service.pointer(batch(.begin), connection: b)
        await #expect(throws: ProtocolError.self) { try await service.pointer(batch(.move(x: 0.1, y: 0.1)), connection: a) }
        try await service.pointer(batch(.end), connection: a)          // late: b keeps it
        try await service.pointer(batch(.move(x: 0.2, y: 0.2)), connection: b)
        #expect(await sent(worker).map { $0["kind"] } == ["begin", "begin", "move"])
        await service.shutdownAll()
    }

    @Test func aFailedEventEndsThePointer() async throws {
        let (service, worker) = try await make()
        try await service.pointer(batch(.begin), connection: a)
        await worker.setThrowing("pointer")
        await #expect(throws: (any Error).self) {
            try await service.pointer(batch(.move(x: 0.1, y: 0.1), .buttons(1)), connection: a)
        }
        #expect(await sent(worker).map { $0["kind"] } == ["begin", "move", "end"])
        await #expect(throws: ProtocolError.self) { try await service.pointer(batch(.buttons(1)), connection: a) }
        await service.shutdownAll()
    }

    /// The last hold (the worker goes warm) and one of two, by release and by a lost connection.
    @Test(arguments: [true, false], [true, false])
    func theOwnersGoingEndsThePointer(connectionLost: Bool, last: Bool) async throws {
        let (service, worker) = try await make()
        if last { try await service.release(device, holder: b) }
        try await service.pointer(batch(.begin, .buttons(1)), connection: a)
        if connectionLost { await service.connectionEnded(a) } else { try await service.release(device, holder: a) }
        #expect(await waitFor { await sent(worker).last == ["kind": "end"] })
        #expect(await sent(worker).count == 3)
        await service.shutdownAll()
    }

    /// The last hold goes while a batch is stuck: a client back before it finished starts behind the old pointer's `end`.
    @Test func aPointerBegunAfterReattachingOutlivesTheOldOnesEnd() async throws {
        let (service, worker) = try await make(StubWorker(capabilities: ["hid", "pointer"], hangOps: ["pointer"]))
        try await service.release(device, holder: b)
        let stuck = Task { try await service.pointer(batch(.begin, .buttons(1)), connection: a) }
        #expect(await waitFor { await sent(worker).count == 1 })
        await service.connectionEnded(a)
        _ = try await service.attach(device, holder: b, wantsRing: false)
        let again = Task { try await service.pointer(batch(.begin), connection: b) }
        #expect(await staysFalse(for: .milliseconds(100)) { await sent(worker).count > 1 })
        await worker.unhang("pointer")
        _ = await stuck.result
        try await again.value
        #expect(await sent(worker).map { $0["kind"] } == ["begin", "buttons", "end", "begin"])
        await service.shutdownAll()
    }

    @Test func anotherHoldersGoingLeavesIt() async throws {
        let (service, worker) = try await make()
        try await service.pointer(batch(.begin), connection: a)
        try await service.release(device, holder: b)
        try await service.pointer(batch(.move(x: 0.1, y: 0.1)), connection: a)
        #expect(await sent(worker).map { $0["kind"] } == ["begin", "move"])
        await service.shutdownAll()
    }
}
