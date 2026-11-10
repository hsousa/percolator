import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct TerminalStreamIDTests {
    @Test func idsCountUpFromOne() {
        #expect(DaemonClient.nextTerminalStreamID(after: 1) == 2)
        #expect(DaemonClient.nextTerminalStreamID(after: 5) == 6)
    }

    /// The id after the last terminal id wraps to 1, skipping the video (01…) and reserved (1…) ranges.
    @Test func wrapsBeforeTheVideoRange() {
        #expect(DaemonClient.nextTerminalStreamID(after: 0x3FFF_FFFF) == 1)
        #expect(DaemonClient.nextTerminalStreamID(after: 0x3FFF_FFFE) == 0x3FFF_FFFF)
    }

    /// Edge: a counter that somehow sits in the video/port ranges, or wraps past zero, comes back to 1, never 0.
    @Test func wrapsToOneNotZero() {
        #expect(DaemonClient.nextTerminalStreamID(after: 0xFFFF_FFFF) == 1)
        #expect(DaemonClient.nextTerminalStreamID(after: 0x8000_0000) == 1)
        #expect(DaemonClient.nextTerminalStreamID(after: 0x4000_0000) == 1)
        #expect(DaemonClient.nextTerminalStreamID(after: 0) == 1)
    }

    @Test(arguments: [1, 2, 0x3FFF_FFFE, 0x3FFF_FFFF, 0x4000_0000, 0x7FFF_FFFF, 0x8000_0000, 0xBFFF_FFFF, 0xFFFF_FFFF] as [UInt32])
    func neverReturnsAVideoOrReservedId(start: UInt32) {
        var id = start
        for _ in 0..<3 {
            id = DaemonClient.nextTerminalStreamID(after: id)
            #expect(id != 0)
            #expect(!SimulatorWire.isVideoStream(id))
            #expect(!TerminalData.isReservedStream(id))
        }
    }
}
