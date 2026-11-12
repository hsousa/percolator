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

    @Test func terminalFramesStillReachTheirOwnerAndReservedIDsAreDropped() async throws {
        let terminal = TerminalID(host: PortHarness.welcome.hostID, local: "t1")
        let terminalStream = Locked<UInt32>(0)
        let h = try await PortHarness.start { _, request, _ in
            switch request {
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
        let (_, events) = try await h.client.subscribe(terminal: terminal)
        let terminalID = terminalStream.withLock { $0 }
        #expect(!SimulatorWire.isVideoStream(terminalID) && !TerminalData.isReservedStream(terminalID))
        await h.out.data(0x8000_0001, Data("reserved".utf8))
        await h.out.data(terminalID, Data("term".utf8))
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
        let response = try await h.client.request(.hostCheckAccess)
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

    // MARK: Browser media (#317): shares the video id space, routed before simulator lanes

    private static let tab = BrowserTabID(host: PortHarness.welcome.hostID, local: "b")

    private func browserConfig(epoch: UInt32) -> SimulatorLaneMessage {
        .config(codec: .h264, pixelWidth: 64, pixelHeight: 32, displayScale: 1, orientationDegrees: 0, epoch: epoch, parameterSets: [])
    }

    private func ended(_ h: PortHarness, _ id: UInt32, _ reason: BrowserMediaEndReason) async {
        try? await h.serverEnd.send(Envelope.browserMediaEnded(BrowserMediaEnded(tabID: Self.tab, streamID: id, reason: reason)).frame())
    }

    private func lastState(_ lane: BrowserMediaLane) async -> BrowserMediaLaneState? {
        var last: BrowserMediaLaneState?
        for await state in lane.states { last = state }
        return last
    }

    @Test func browserAndSimulatorLanesShareTheVideoIdSpace() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let browserSink = RecordingFrameSink()
        let simulatorSink = FakeLaneSink()
        let browser = await h.client.openBrowserMediaLane(streamID: Self.a, epoch: 3, sink: browserSink)
        let simulator = await h.client.openSimulatorLane(streamID: Self.b, sink: simulatorSink, maxLongSide: 0, codecPrefs: [.h264])
        await browser.start()
        await simulator.start()
        #expect(await pollUntil { sentLane(h, Self.a) == [.start(version: SimulatorLaneMessage.laneVersion, epoch: 3, maxLongSide: 0, codecPrefs: [.h264])] })
        await push(h, Self.a, browserConfig(epoch: 3))
        await push(h, Self.a, laneFrame(0))
        await push(h, Self.b, laneConfig(epoch: 1))
        await push(h, Self.b, laneFrame(9))
        await browserSink.waitFor(decodes: 1)
        #expect(await browserSink.decodes.map(\.seq) == [0])
        #expect(await pollUntil { simulatorSink.decoded == [9] })
        #expect(await pollUntil { sentLane(h, Self.a).contains { if case .ack(3, 0, _) = $0 { true } else { false } } })
        // Undecodable bytes on a browser id are dropped there, never handed to a simulator lane.
        await h.out.data(Self.a, Data([0xEE]))
        await push(h, Self.a, laneFrame(1, key: false))
        await browserSink.waitFor(decodes: 2)
        #expect(try await h.client.request(.hostCheckAccess) == .accepted)
    }

    @Test func aBrowserLaneWinsItsIdOverASimulatorLane() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let browserSink = RecordingFrameSink()
        let simulatorSink = FakeLaneSink()
        let simulator = await h.client.openSimulatorLane(streamID: Self.a, sink: simulatorSink, maxLongSide: 0, codecPrefs: [.h264])
        await simulator.start()
        let browser = await h.client.openBrowserMediaLane(streamID: Self.a, epoch: 1, sink: browserSink)
        await browser.start()
        await push(h, Self.a, browserConfig(epoch: 1))
        await browserSink.waitFor(configures: 1)
        #expect(simulatorSink.configs.isEmpty)
    }

    @Test func theEndedEnvelopeEndsTheLaneItNamesOnly() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let sinkA = RecordingFrameSink()
        let laneA = await h.client.openBrowserMediaLane(streamID: Self.a, epoch: 1, sink: sinkA)
        let laneB = await h.client.openBrowserMediaLane(streamID: Self.b, epoch: 1, sink: RecordingFrameSink())
        await laneA.start()
        await laneB.start()
        await push(h, Self.a, browserConfig(epoch: 1))
        await push(h, Self.a, laneFrame(0))
        await sinkA.waitFor(decodes: 1)
        #expect(await pollUntil { sentLane(h, Self.a).contains { if case .ack = $0 { true } else { false } } })
        await ended(h, Self.a, .tabGone)
        await push(h, Self.a, laneFrame(1))              // after the end: unrouted, dropped
        await ended(h, 0x4000_0099, .stalled)            // unknown id: ignored
        #expect(await lastState(laneA) == .ended(.tabGone))
        #expect(await h.client.browserMediaLanes[Self.a] == nil)
        #expect(await h.client.browserMediaLanes[Self.b] === laneB)
        #expect(laneB.currentState == .starting)
        #expect(await sinkA.decodes.map(\.seq) == [0])
        // Closing a lane the daemon already ended sends nothing. A marker on the id goes out after anything the close
        // could have sent (one connection, in order): once it arrives, nothing came before it.
        await h.client.closeBrowserMediaLane(laneA)
        let marker = await h.client.openBrowserMediaLane(streamID: Self.a, epoch: 2, sink: RecordingFrameSink())
        await marker.start()
        let markerStart = SimulatorLaneMessage.start(version: SimulatorLaneMessage.laneVersion, epoch: 2, maxLongSide: 0,
                                                     codecPrefs: [.h264])
        #expect(await pollUntil { sentLane(h, Self.a).contains(markerStart) })
        #expect(!sentLane(h, Self.a).contains(.stop(.normal)))
        // A late frame for the ended id never acks: only frame 0 was acked.
        #expect(sentLane(h, Self.a).filter { if case .ack = $0 { true } else { false } }.count == 1)
    }

    @Test func closeSendsStopOnlyForTheOwnerAndReopeningSupersedes() async throws {
        let h = try await PortHarness.start()
        defer { Task { await h.stop() } }
        let first = await h.client.openBrowserMediaLane(streamID: Self.a, epoch: 1, sink: RecordingFrameSink())
        await first.start()
        let second = await h.client.openBrowserMediaLane(streamID: Self.a, epoch: 2, sink: RecordingFrameSink())
        #expect(await lastState(first) == .superseded)
        await h.client.closeBrowserMediaLane(first)       // not the owner: nothing sent
        #expect(await h.client.browserMediaLanes[Self.a] === second)
        await second.start()
        await h.client.closeBrowserMediaLane(second)
        #expect(await pollUntil { sentLane(h, Self.a).last == .stop(.normal) })
        #expect(sentLane(h, Self.a).filter { $0 == .stop(.normal) }.count == 1)
        #expect(await lastState(second) == .ended(.detached))
        #expect(await h.client.browserMediaLanes.isEmpty)
    }

    @Test func connectionLossEndsBrowserLanesConnectionLost() async throws {
        let h = try await PortHarness.start()
        let lane = await h.client.openBrowserMediaLane(streamID: Self.a, epoch: 1, sink: RecordingFrameSink())
        await lane.start()
        await h.stop()
        #expect(await lastState(lane) == .connectionLost)
        let late = await h.client.openBrowserMediaLane(streamID: Self.b, epoch: 1, sink: RecordingFrameSink())
        #expect(await lastState(late) == .connectionLost)
    }

    @Test func mediaRequestsMapTheirAnswers() async throws {
        let h = try await PortHarness.start { _, request, _ in
            switch request {
            case .browserMediaAttach(let params) where params.maxFps == 30: .browserMedia(BrowserMediaAttached(streamID: Self.a, epoch: 4))
            case .browserMediaAttach: .failure(ProtocolError(code: .notSubscribed, message: "sub first"))
            case .browserMediaDetach: .accepted
            case .browserInput(let params) where params.remote == .copy: .browserSelection(BrowserSelection(text: "hi"))
            case .browserInput(let params) where params.remote == .cut: .browserViewport(BrowserViewport(w: 1, h: 1, scale: 1))
            case .browserInput: .accepted
            case .browserGeometry(let params) where params.w == 1: .failure(ProtocolError(code: .invalidRequest, message: "no inspector"))
            case .browserGeometry(let params) where params.w == 2: .accepted
            case .browserGeometry(let params): .browserViewport(BrowserViewport(w: params.w, h: params.h, scale: 2))
            default: .accepted
            }
        }
        defer { Task { await h.stop() } }
        let attached = try await h.client.attachBrowserMedia(BrowserMediaAttachParams(tabID: Self.tab, maxPixels: 4096, maxFps: 30, codecs: [.h264]))
        #expect(attached == BrowserMediaAttached(streamID: Self.a, epoch: 4))
        await #expect(throws: ProtocolError.self) {
            try await h.client.attachBrowserMedia(BrowserMediaAttachParams(tabID: Self.tab, maxPixels: 4096, maxFps: 60, codecs: [.h264]))
        }
        try await h.client.detachBrowserMedia(BrowserMediaDetachParams(tabID: Self.tab))
        #expect(try await h.client.sendRemoteInput(BrowserInputParams(tabID: Self.tab, remote: .copy)) == BrowserSelection(text: "hi"))
        #expect(try await h.client.sendRemoteInput(BrowserInputParams(tabID: Self.tab, remote: .text("x"))) == nil)
        await #expect(throws: ClientError.unexpectedResponse) {
            try await h.client.sendRemoteInput(BrowserInputParams(tabID: Self.tab, remote: .cut))
        }
        #expect(h.requests.contains(.browserMediaDetach(BrowserMediaDetachParams(tabID: Self.tab))))
        // #418: the inspector pane's size.
        let size = BrowserGeometryParams(tabID: Self.tab, w: 800, h: 300, scale: 2, surface: .inspector)
        #expect(try await h.client.setBrowserGeometry(size) == BrowserViewport(w: 800, h: 300, scale: 2))
        await #expect(throws: ProtocolError.self) {
            try await h.client.setBrowserGeometry(BrowserGeometryParams(tabID: Self.tab, w: 1, h: 1, surface: .inspector))
        }
        await #expect(throws: ClientError.unexpectedResponse) {
            try await h.client.setBrowserGeometry(BrowserGeometryParams(tabID: Self.tab, w: 2, h: 1, surface: .inspector))
        }
    }
}
