import Foundation
import Testing
@testable import PercolatorClient

/// #278: a tab over a same-port forward loads the original URL and never needs the rewrite.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TabForwardingSamePortTests {
    @Test func aSamePortLeaseReturnsTheIdenticalURLAndClassifiesAsForwarded() async throws {
        let port = try await LocalPortHolder.freePort()
        let forwards = PortForwards(
            source: { EchoTunnel() },
            settings: { PortForwardSettings(sameLocalPort: true, autoForward: true, denied: PortSet(parsing: ""), fallback: nil) },
            start: { port, binding, source in try await ForwardListener.start(remotePort: port, binding: binding, source: source) },
            afterStart: {})
        let tab = TabForwarding(forwards: forwards)
        let url = URL(string: "http://localhost:\(port)/x?a=1#f")!
        #expect(tab.classify(url) == .forward(remotePort: port))
        let target = try await tab.target(for: url)
        #expect(target == url)
        #expect(tab.rewrite.forwards[port] == port)
        #expect(tab.classify(url) == .alreadyForwarded)
        #expect(tab.original(target) == url)
        #expect(try await tab.target(for: url) == url)
        #expect(await forwards.activeRemotePorts == [port])
        await tab.release()
        await forwards.closeAll()
    }
}
