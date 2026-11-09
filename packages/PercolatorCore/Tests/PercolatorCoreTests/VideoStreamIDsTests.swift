import Foundation
import Testing
@testable import PercolatorCore
import PercolatorProtocol

/// One video stream id space per connection shared by simulator lanes and browser media (#317).
@Suite(.timeLimit(.minutes(1))) struct VideoStreamIDsTests {
    @Test func simulatorAndBrowserShareOneCounterPerConnection() {
        let ids = VideoStreamIDs()
        let c = UUID()
        let a = ids.allocate(connection: c, owner: .simulator)
        let b = ids.allocate(connection: c, owner: .browser)
        #expect(a == SimulatorWire.streamFlag | 1 && b == SimulatorWire.streamFlag | 2)
        #expect(ids.owner(connection: c, id: a) == .simulator && ids.owner(connection: c, id: b) == .browser)
        #expect(ids.owner(connection: UUID(), id: a) == nil)
        #expect(SimulatorWire.isVideoStream(a) && SimulatorWire.isVideoStream(b))
        #expect(ids.allocate(connection: UUID(), owner: .browser) == SimulatorWire.streamFlag | 1, "counters are per connection")
    }

    @Test func wrapSkipsLiveIdsOfEitherOwner() {
        let ids = VideoStreamIDs()
        let c = UUID()
        let first = ids.allocate(connection: c, owner: .browser)   // ...|1
        ids.setCounter(VideoStreamIDs.maxCounter - 1, connection: c)   // next = value + 1 (as `SimulatorLanes.setCounter`)
        #expect(ids.allocate(connection: c, owner: .simulator) == SimulatorWire.streamFlag | 0x3FFF_FFFF)
        #expect(ids.allocate(connection: c, owner: .simulator) == SimulatorWire.streamFlag | 2)  // 1 is live (browser)
        ids.release(connection: c, id: first)
        #expect(ids.owner(connection: c, id: first) == nil)
        ids.release(connection: c, id: first)   // twice: harmless
        ids.release(connection: UUID(), id: first)
        ids.connectionEnded(c)
        #expect(ids.allocate(connection: c, owner: .browser) == SimulatorWire.streamFlag | 1)
    }

    /// The lanes allocate through the shared ids: a browser id is never handed to a simulator stream, and a forgotten
    /// stream's id goes back.
    @Test func simulatorLanesAllocateFromTheSharedSpace() async {
        let ids = VideoStreamIDs()
        let lanes = SimulatorLanes(makeLane: { _ in nil }, ids: ids)
        let c = UUID()
        let session = SessionID(host: HostID(rawValue: "t"), local: "s")
        let browser = ids.allocate(connection: c, owner: .browser)
        let sim = await lanes.allocateStreamID(connection: c, udid: "A", sessionID: session)
        #expect(sim != browser && ids.owner(connection: c, id: sim) == .simulator)
        await lanes.connectionEnded(c)
        #expect(ids.owner(connection: c, id: sim) == nil)
        #expect(ids.owner(connection: c, id: browser) == .browser, "the other owner's ids stay until the server ends the connection")
    }
}
