import Foundation
import PercolatorProtocol

/// How the push sender reaches a relay (#1126): one JSON `POST`. The seam tests replace; nothing else talks to a relay.
protocol PushHTTP: Sendable {
    /// POSTs `body` (JSON) to `url` and answers the status code; throws on a transport failure or after `timeout`.
    func post(_ url: URL, body: Data, timeout: Duration) async throws -> Int
}

/// `PushHTTP` over an ephemeral `URLSession` (no cookies, cache or credentials).
struct URLSessionPushHTTP: PushHTTP {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        session = URLSession(configuration: configuration)
    }

    func post(_ url: URL, body: Data, timeout: Duration) async throws -> Int {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = TimeInterval(timeout.components.seconds) + TimeInterval(timeout.components.attoseconds) / 1e18
        let (_, response) = try await session.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }
}

/// Whether the person is away from every Mac client for a push of `kind` to `device` (ADR 0033 routing). #1127 makes
/// the real one; until then every push counts as away.
protocol PushRoutingGate: Sendable {
    func isAway(device: String, kind: NotificationKind) async -> Bool
}

/// The gate until #1127: always away.
struct AlwaysAwayGate: PushRoutingGate {
    func isAway(device: String, kind: NotificationKind) async -> Bool { true }
}
