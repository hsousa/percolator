import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DaemonClientSimulatorLaneTests {
    private static let a: UInt32 = 0x4000_0001
    private static let b: UInt32 = 0x4000_0002

    private func push(_ h: PortHarness, _ id: UInt32, _ message: SimulatorLaneMessage) async {
        try? await h.serverEnd.send(message.frame(streamID: id))
    }

    private func sentLane(_ h: PortHarness, _ id: UInt32) -> [SimulatorLaneMessage] {
        h.data.filter { $0.streamID == id }.compactMap { SimulatorLaneMessage(data: $0) }
    }

    @Test func videoFramesReachTheLaneAndAcksGoBackOnTheStream() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let sink = FakeLaneSink()
        let lane = await h.client.openSimulatorLane(streamID: Self.a, sink: sink, maxLongSide: 640, codecPrefs: [.h264], clock: { 5 })
        await lane.start()
        #expect(await pollUntil { sentLane(h, Self.a).count == 1 })
        await push(h, Self.a, laneConfig(epoch: 1))
        await push(h, Self.a, laneFrame(0))
        #expect(await pollUntil { sink.decoded == [0] })
        #expect(await pollUntil { sentLane(h, Self.a).contains(.ack(epoch: 1, seq: 0, receiptUs: 5)) })
    }

    @Test func terminalAndPortFramesStillReachTheirOwners() async throws {
        let terminal = TerminalID(host: PortHarness.welcome.hostID, local: "t1")
        let terminalStream = Locked<UInt32>(0)
        let h = try await PortHarness.start { _, request, _ in
            switch request {
            case .portOpen: return .portOpened(PortOpened(streamID: 0x8000_0001))
            case .terminalSubscribe(let params):
                terminalStream.withLock { $0 = params.streamID }
                return .terminalStream(TerminalSubscription(
                    terminalID: terminal, streamID: params.streamID, replayStart: 0, replayEnd: 0, cols: 80, rows: 24,
                    info: TerminalInfo(id: terminal, name: "sh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))
                ))
            default: return .accepted
            }
        }
        defer { Task { await h.stop() } }
        let sink = FakeLaneSink()
        let lane = await h.client.openSimulatorLane(streamID: Self.a, sink: sink, maxLongSide: 0, codecPrefs: [.h264])
        await lane.start()
        #expect(await pollUntil { sentLane(h, Self.a).count == 1 })
        let sentBefore = sentLane(h, Self.a).count
        let stream = try await h.client.openPort(1)
        let (_, events) = try await h.client.subscribe(terminal: terminal)
        let terminalID = terminalStream.withLock { $0 }
        #expect(!SimulatorWire.isVideoStream(terminalID) && !PortWire.isPortStream(terminalID))
        await h.out.data(0x8000_0001, Data("port".utf8))
        await h.out.data(terminalID, Data("term".utf8))
        var it = stream.makeAsyncIterator()
        #expect(await it.next() == Data("port".utf8))
        var terminalEvents = events.makeAsyncIterator()
        #expect(await terminalEvents.next() == .output(Data("term".utf8)))
        // The lane saw nothing: still starting, no sink calls, nothing new sent on its stream.
        #expect(lane.currentState == .starting)
        #expect(sink.configs.isEmpty && sink.decoded.isEmpty)
        #expect(sentLane(h, Self.a).count == sentBefore)
    }

    @Test func unknownVideoStreamAndGarbageAreIgnoredAndTheConnectionStaysUp() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let sink = FakeLaneSink()
        let lane = await h.client.openSimulatorLane(streamID: Self.a, sink: sink, maxLongSide: 0, codecPrefs: [.h264])
        await lane.start()
        await push(h, Self.b, laneConfig(epoch: 1))
        await h.out.data(Self.a, Data([0xEE, 1, 2]))
        await h.out.data(Self.a, Data())
        await push(h, Self.a, laneConfig(epoch: 1))
        #expect(await pollUntil { sink.configs.count == 1 })
        let response = try await h.client.request(.portClose(PortCloseParams(streamID: 1)))
        #expect(response == .accepted)
    }

    @Test func linesOnDifferentStreamsAreIndependent() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let sinkA = FakeLaneSink()
        let sinkB = FakeLaneSink()
        let laneA = await h.client.openSimulatorLane(streamID: Self.a, sink: sinkA, maxLongSide: 0, codecPrefs: [.h264])
        let laneB = await h.client.openSimulatorLane(streamID: Self.b, sink: sinkB, maxLongSide: 0, codecPrefs: [.h264])
        await laneA.start()
        await laneB.start()
        await push(h, Self.a, laneConfig(epoch: 1))
        await push(h, Self.a, laneFrame(0))
        #expect(await pollUntil { sinkA.decoded == [0] })
        #expect(sinkB.configs.isEmpty && sinkB.decoded.isEmpty)
        await push(h, Self.b, laneConfig(epoch: 1))
        await push(h, Self.b, laneFrame(7))
        #expect(await pollUntil { sinkB.decoded == [7] })
        #expect(sinkA.decoded == [0])
    }

    @Test func closeSimulatorLaneRemovesRoutingAndSendsStop() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let sink = FakeLaneSink()
        let lane = await h.client.openSimulatorLane(streamID: Self.a, sink: sink, maxLongSide: 0, codecPrefs: [.h264])
        await lane.start()
        await push(h, Self.a, laneConfig(epoch: 1))
        #expect(await pollUntil { sink.configs.count == 1 })
        await h.client.closeSimulatorLane(lane)
        #expect(await h.client.simulatorLanes.isEmpty)
        #expect(await pollUntil { sentLane(h, Self.a).contains(.stop(.normal)) })
        await push(h, Self.a, laneFrame(0))
        try await Task.sleep(for: .milliseconds(50))
        #expect(sink.decoded.isEmpty)
        var last: SimulatorLaneState?
        for await state in lane.states { last = state }
        #expect(last == .stopped(.normal))
    }

    private func start(_ epoch: UInt32) -> SimulatorLaneMessage {
        .start(version: SimulatorLaneMessage.laneVersion, epoch: epoch, maxLongSide: 0, codecPrefs: [.h264])
    }

    /// #290: the daemon supersedes a connection's stream silently, so superseding is client-local: a second lane on an
    /// id ends the first `.superseded`, which then sends nothing (its `stop` would end the new lane's stream).
    @Test func aSecondLaneOnTheSameIdSupersedesTheFirstLocally() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let sinkA = FakeLaneSink()
        let sinkB = FakeLaneSink()
        let laneA = await h.client.openSimulatorLane(streamID: Self.a, sink: sinkA, maxLongSide: 0, codecPrefs: [.h264])
        await laneA.start()
        await laneA.start()
        #expect(await pollUntil { sentLane(h, Self.a) == [start(1), start(2)] })
        let laneB = await h.client.openSimulatorLane(streamID: Self.a, sink: sinkB, maxLongSide: 0, codecPrefs: [.h264])
        var last: SimulatorLaneState?
        for await state in laneA.states { last = state }
        #expect(last == .stopped(.superseded))
        // B continues after A's epoch: a straggling ack of A's stream never credits B's.
        await laneB.start()
        #expect(await pollUntil { sentLane(h, Self.a).last == start(3) })
        await h.client.closeSimulatorLane(laneA)
        await laneA.start()
        await laneA.stop()
        #expect(await h.client.simulatorLanes[Self.a] === laneB)
        try await Task.sleep(for: .milliseconds(50))
        #expect(sentLane(h, Self.a) == [start(1), start(2), start(3)])
        await push(h, Self.a, laneConfig(epoch: 3))
        await push(h, Self.a, laneFrame(0))
        #expect(await pollUntil { sinkB.decoded == [0] })
        #expect(sinkA.decoded.isEmpty)
        // Closing the owner stops it; a later lane on the id continues after its epoch.
        await h.client.closeSimulatorLane(laneB)
        #expect(await pollUntil { sentLane(h, Self.a).last == .stop(.normal) })
        let laneC = await h.client.openSimulatorLane(streamID: Self.a, sink: FakeLaneSink(), maxLongSide: 0, codecPrefs: [.h264])
        await laneC.start()
        #expect(await pollUntil { sentLane(h, Self.a).last == start(4) })
    }

    @Test func connectionCloseEndsEveryLaneStateStreamStopped() async throws {
        let h = try await PortHarness.start()
        let lane = await h.client.openSimulatorLane(streamID: Self.a, sink: FakeLaneSink(), maxLongSide: 0, codecPrefs: [.h264])
        await lane.start()
        await h.stop()
        var last: SimulatorLaneState?
        for await state in lane.states { last = state }
        guard case .stopped? = last else {
            Issue.record("last state \(String(describing: last))")
            return
        }
        // Opening on a closed client yields a finished lane.
        let late = await h.client.openSimulatorLane(streamID: Self.b, sink: FakeLaneSink(), maxLongSide: 0, codecPrefs: [.h264])
        var lateLast: SimulatorLaneState?
        for await state in late.states { lateLast = state }
        guard case .stopped? = lateLast else {
            Issue.record("late last \(String(describing: lateLast))")
            return
        }
    }
}
