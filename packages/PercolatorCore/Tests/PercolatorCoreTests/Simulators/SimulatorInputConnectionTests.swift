import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SimulatorInputConnectionTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private let a = UUID()
    private let b = UUID()

    private func make(worker: StubWorker = StubWorker()) -> SimulatorService {
        SimulatorService(simctl: FakeSimctl(responses: []), workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                         validator: SimulatorProvider.validateLoose)
    }

    private func device() -> SimulatorDeviceParams { SimulatorDeviceParams(sessionID: session, udid: "A1") }

    private func batch(_ seq: UInt64, _ x: Double, count: Int = 1, phase: SimulatorTouch.Phase = .down) -> SimulatorInputParams {
        SimulatorInputParams(sessionID: session, udid: "A1", seq: seq,
                             events: Array(repeating: SimulatorTouch(phase: phase, x: x, y: 0.5, pointer: 0), count: count))
    }

    private func xs(_ worker: StubWorker) async -> [String] { await worker.requests.compactMap { $0.args["x"] } }

    @Test func eachConnectionHasItsOwnSeq() async throws {
        let worker = StubWorker()
        let service = make(worker: worker)
        try await service.attach(device())
        try await service.input(batch(1, 0.1), connection: a)
        try await service.input(batch(2, 0.2), connection: a)
        try await service.input(batch(1, 0.3), connection: a) // A's repeat: dropped
        try await service.input(batch(1, 0.4), connection: b) // B's own seq 1: applied
        #expect(await xs(worker) == ["0.100000", "0.200000", "0.400000"])
    }

    @Test func seqAtOrBelowLastIsIgnoredPerConnection() async throws {
        let worker = StubWorker()
        let service = make(worker: worker)
        try await service.attach(device())
        try await service.input(batch(5, 0.5), connection: a)
        try await service.input(batch(5, 0.6), connection: a)
        try await service.input(batch(3, 0.7), connection: a)
        try await service.input(batch(6, 0.8), connection: a)
        #expect(await xs(worker) == ["0.500000", "0.800000"])
    }

    @Test func batchesFromTwoConnectionsNeverInterleave() async throws {
        let worker = StubWorker(holdFirstTouch: true)
        let service = make(worker: worker)
        try await service.attach(device())
        let first = Task { try await service.input(batch(1, 0.1, count: 5), connection: a) }
        await worker.waitUntilHeld()
        let second = Task { try await service.input(batch(1, 0.2, count: 5), connection: b) }
        while await service.pendingInputBatches(udid: "A1") < 2 { await Task.yield() }
        await worker.release()
        try await first.value
        try await second.value
        #expect(await xs(worker) == Array(repeating: "0.100000", count: 5) + Array(repeating: "0.200000", count: 5))
    }

    @Test func connectionEndedLetsANewConnectionRestartAtOne() async throws {
        let worker = StubWorker()
        let service = make(worker: worker)
        try await service.attach(device())
        try await service.input(batch(7, 0.1), connection: a)
        try await service.input(batch(1, 0.2), connection: b)
        await service.connectionEnded(a)
        let reborn = UUID()
        try await service.input(batch(1, 0.3), connection: reborn)
        try await service.input(batch(2, 0.4), connection: b) // B untouched by A ending
        try await service.input(batch(1, 0.5), connection: b) // and still deduplicated
        #expect(await xs(worker) == ["0.100000", "0.200000", "0.300000", "0.400000"])
    }

    @Test func detachClearsEveryConnectionsSeq() async throws {
        let worker = StubWorker()
        let service = make(worker: worker)
        try await service.attach(device())
        try await service.input(batch(4, 0.1), connection: a)
        try await service.input(batch(4, 0.2), connection: b)
        try await service.detach(device())
        try await service.attach(device())
        try await service.input(batch(1, 0.3), connection: a)
        try await service.input(batch(1, 0.4), connection: b)
        #expect(await xs(worker) == ["0.100000", "0.200000", "0.300000", "0.400000"])
    }

    @Test func failedBatchConsumesItsSeq() async throws {
        let worker = StubWorker(failingPhases: ["down"])
        let service = make(worker: worker)
        try await service.attach(device())
        await #expect(throws: (any Error).self) { try await service.input(batch(1, 0.1), connection: a) }
        try await service.input(batch(1, 0.2), connection: a) // same seq again: dropped, not retried
        await #expect(throws: (any Error).self) { try await service.input(batch(1, 0.3), connection: b) } // B applies its seq 1
        #expect(await xs(worker) == ["0.100000", "0.300000"])
    }

    @Test func connectionlessCallersShareOneCounter() async throws {
        let worker = StubWorker()
        let service = make(worker: worker)
        try await service.attach(device())
        try await service.input(batch(2, 0.1))
        try await service.input(batch(2, 0.2), connection: SimulatorService.noConnection) // same counter: dropped
        try await service.input(batch(1, 0.3)) // below: dropped
        try await service.input(batch(3, 0.4), connection: SimulatorService.noConnection)
        #expect(await xs(worker) == ["0.100000", "0.400000"])
    }

    /// Through `RequestHandler`: `simulator.input` carries the request's connection, and `connectionEnded` reaches the
    /// simulator service (that connection's counter restarts).
    @Test func theHandlerThreadsTheConnectionAndItsEnd() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let worker = StubWorker()
        let service = make(worker: worker)
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals,
                                     hostID: ManagerFixture.host, gate: .test, simulators: service)
        try await service.attach(device())
        func input(_ seq: UInt64, _ x: Double, _ connection: UUID) async -> Response {
            await handler.handle(.simulatorInput(batch(seq, x)), connection: connection, isRemote: false)
        }
        #expect(await input(3, 0.1, a) == .accepted)
        #expect(await input(1, 0.2, b) == .accepted) // B's own counter
        #expect(await input(3, 0.3, a) == .accepted) // A's repeat: dropped
        await handler.connectionEnded(a)
        #expect(await input(1, 0.4, a) == .accepted) // A restarts at 1
        #expect(await xs(worker) == ["0.100000", "0.200000", "0.400000"])
        await service.shutdownAll()
    }
}
