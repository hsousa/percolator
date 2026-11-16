import PercolatorClient
import Testing

@testable import PercolatorCore

/// A parked renderer's missed output is capped at the daemon's scrollback (#635): past it the replay parses less.
@Suite(.timeLimit(.minutes(1)))
struct TerminalParkedDeltaLimitTests {
    @Test @MainActor func theClientsParkedDeltaCapIsTheDaemonsScrollback() {
        #expect(TerminalSession.maxParkedDeltaBytes == TerminalOutputHub.defaultScrollbackCapacity)
    }
}
