import Foundation
import PercolatorProtocol

/// Why the relay didn't register this device (ADR 0033). Shown in Settings ▸ Notifications.
public enum PushRelayError: Error, Equatable, Sendable {
    /// No answer: offline, DNS, TLS, timeout.
    case unreachable(String)
    /// An HTTP status other than 200 (`429` rate limited, `503` down, `400` refused).
    case status(Int)
    /// A 200 whose body isn't `{id, secret}` with a valid id.
    case malformedAnswer
}

/// `POST <relay>/register` (hsousa/push-relay README): the APNs token for this app's topic, plus the id and secret of
/// an earlier registration so the relay keeps that id.
public struct PushRelayRegisterRequest: Codable, Equatable, Sendable {
    public var app = "percolator"
    public var provider = "apns"
    public var topic: String
    /// The APNs device token, lowercase hex.
    public var token: String
    public var sandbox: Bool
    public var id: String?
    public var secret: String?

    public init(topic: String, token: String, sandbox: Bool, id: String? = nil, secret: String? = nil) {
        self.topic = topic
        self.token = token
        self.sandbox = sandbox
        self.id = id
        self.secret = secret
    }
}

/// The relay's answer to `/register`.
public struct PushRelayRegistered: Codable, Equatable, Sendable {
    public var id: String
    public var secret: String

    public init(id: String, secret: String) {
        self.id = id
        self.secret = secret
    }
}

/// The relay's HTTP API. `send` is the seam: tests pass a fake, never the live relay.
public struct PushRelayClient: Sendable {
    public typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public let origin: URL
    private let send: Send

    public init(origin: URL, send: @escaping Send = { try await URLSession.shared.data(for: $0) }) {
        self.origin = origin
        self.send = send
    }

    public func register(_ body: PushRelayRegisterRequest) async throws(PushRelayError) -> PushRelayRegistered {
        var request = URLRequest(url: origin.appending(path: "register"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 30
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        request.httpBody = try? encoder.encode(body)
        let data: Data
        let response: URLResponse
        do { (data, response) = try await send(request) } catch { throw .unreachable(error.localizedDescription) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw .status(status) }
        guard let answer = try? JSONDecoder().decode(PushRelayRegistered.self, from: data), PushRelay.isDeviceID(answer.id),
              !answer.secret.isEmpty else { throw .malformedAnswer }
        return answer
    }
}

extension Data {
    /// Lowercase hex, the form the relay takes an APNs token in.
    var lowercaseHex: String { map { String(format: "%02x", $0) }.joined() }
}
