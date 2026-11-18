import Foundation
import Network
import PercolatorProtocol

/// Holds a real loopback TCP port by listening on it, so a test can make a port "taken". Its port is
/// never used again once released: a parallel `bind(0)` may own it by then (#776, #777).
final class LocalPortHolder: Sendable {
    private let listener: NWListener
    let port: UInt16

    /// A loopback port that refuses connections and that no test can come to hold: below the ephemeral range, so no
    /// `bind(0)` is ever given it, and binding it by number on `127.0.0.1` needs root. Never a port some listener
    /// just released, and not one a test holds without listening either (macOS drops those connects: they time out).
    static let refusingPort: UInt16 = 1

    /// Binds port 0 on `127.0.0.1` and returns once it is listening (`port` = the one it got); throws when it cannot.
    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let nw = try NWListener(using: parameters)
        nw.newConnectionHandler = { $0.cancel() }
        listener = nw
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            let once = ResumeOnce()
            nw.stateUpdateHandler = { update in
                switch update {
                case .ready:
                    if once.claim() { ready.resume() }
                case .failed(let error), .waiting(let error):
                    if once.claim() {
                        nw.cancel()
                        ready.resume(throwing: error)
                    }
                case .cancelled:
                    if once.claim() { ready.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            nw.start(queue: DispatchQueue(label: "percolator.test.port-holder"))
        }
        port = nw.port?.rawValue ?? 0
    }

    /// Stops listening (a test's last use of the port).
    func release() { listener.cancel() }
}
