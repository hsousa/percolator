import Testing
import PercolatorProtocol
import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct DaemonReplacePolicyTests {
    private func details(protocol version: Int, terminals: Int?, agents: Int?) -> VersionMismatch {
        VersionMismatch(daemonVersion: "0.1.0", protocolVersion: version, runningTerminals: terminals, busyAgents: agents)
    }

    @Test func aDaemonBefore26SaysNothingSoThePersonDecides() {
        #expect(!DaemonReplacePolicy.mayReplaceAutomatically(nil, appProtocol: 26))
    }

    @Test func anOlderIdleDaemonIsReplaced() {
        #expect(DaemonReplacePolicy.mayReplaceAutomatically(details(protocol: 25, terminals: 0, agents: 0), appProtocol: 26))
    }

    @Test func aRunningTerminalOrBusyAgentKeepsIt() {
        #expect(!DaemonReplacePolicy.mayReplaceAutomatically(details(protocol: 25, terminals: 1, agents: 0), appProtocol: 26))
        #expect(!DaemonReplacePolicy.mayReplaceAutomatically(details(protocol: 25, terminals: 0, agents: 1), appProtocol: 26))
    }

    /// #1253: a background task dies with the daemon; a daemon predating the count (nil) reads none, as before.
    @Test func aBackgroundTaskKeepsIt() {
        var busy = details(protocol: 25, terminals: 0, agents: 0)
        busy.backgroundTasks = 1
        #expect(!DaemonReplacePolicy.mayReplaceAutomatically(busy, appProtocol: 26))
        busy.backgroundTasks = 0
        #expect(DaemonReplacePolicy.mayReplaceAutomatically(busy, appProtocol: 26))
    }

    @Test func anUnknownCountIsNotZero() {
        #expect(!DaemonReplacePolicy.mayReplaceAutomatically(details(protocol: 25, terminals: nil, agents: 0), appProtocol: 26))
        #expect(!DaemonReplacePolicy.mayReplaceAutomatically(details(protocol: 25, terminals: 0, agents: nil), appProtocol: 26))
    }

    @Test func theSameOrANewerProtocolIsNeverReplacedAutomatically() {
        #expect(!DaemonReplacePolicy.mayReplaceAutomatically(details(protocol: 26, terminals: 0, agents: 0), appProtocol: 26))
        #expect(!DaemonReplacePolicy.mayReplaceAutomatically(details(protocol: 27, terminals: 0, agents: 0), appProtocol: 26))
    }

    @Test func theAppProtocolDefaultsToTheCurrentOne() {
        let older = details(protocol: ProtocolVersion.current - 1, terminals: 0, agents: 0)
        #expect(DaemonReplacePolicy.mayReplaceAutomatically(older))
    }
}
