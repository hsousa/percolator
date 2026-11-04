import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite struct TerminalStreamIDTests {
    @Test func idsCountUpFromOne() {
        #expect(DaemonClient.nextTerminalStreamID(after: 1) == 2)
        #expect(DaemonClient.nextTerminalStreamID(after: 5) == 6)
    }

    /// Edge: the id after the last terminal-half id skips the whole port half and starts again at 1.
    @Test func neverEntersThePortHalf() {
        #expect(DaemonClient.nextTerminalStreamID(after: 0x7FFF_FFFF) == 1)
        #expect(PortWire.isPortStream(0x7FFF_FFFF &+ 1))
    }

    /// Edge: a counter that somehow sits in the port half, or wraps past zero, comes back to 1, never 0.
    @Test func wrapsToOneNotZero() {
        #expect(DaemonClient.nextTerminalStreamID(after: 0xFFFF_FFFF) == 1)
        #expect(DaemonClient.nextTerminalStreamID(after: 0x8000_0000) == 1)
    }
}
