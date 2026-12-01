import Foundation
import Observation
import PercolatorProtocol

/// This device's registration at the relay, as kept in the keychain (`PushRelayRegistration.account`).
public struct PushRelayCredentials: Codable, Equatable, Sendable {
    /// The relay's origin (`PushRelay.origin`).
    public var relay: String
    public var id: String
    /// Proves ownership of `id` to the relay; never leaves this device but to the relay.
    public var secret: String
    public var topic: String
    public var sandbox: Bool
    /// The APNs token (hex) the relay holds.
    public var token: String
    public var registeredAt: Date
}

/// The relay registration state machine (ADR 0033, #1128). Registers the APNs token with the relay, keeps the id and
/// secret in the keychain, re-registers on a new token, a changed relay/topic/sandbox, and once `refreshInterval` passed
/// since the last success (the relay forgets devices unused for 60 days). Sends the stored id and secret so the relay
/// keeps the id: hosts hold it. A failure keeps the stored credentials (hosts still push to that id) and shows.
@MainActor @Observable
public final class PushRelayRegistration {
    /// What this build registers as.
    public struct Target: Equatable, Sendable {
        /// The relay's https origin.
        public var relay: String
        /// The app's bundle id (the APNs topic).
        public var topic: String
        /// Debug builds: APNs development environment.
        public var sandbox: Bool

        public init(relay: String, topic: String, sandbox: Bool) {
            self.relay = relay
            self.topic = topic
            self.sandbox = sandbox
        }
    }

    /// The keychain account of the stored credentials.
    public nonisolated static let account = "push.relay"
    /// A week (#1128): keeps the id well inside the relay's 60 days.
    public static let refreshInterval: Duration = .seconds(7 * 24 * 3600)
    /// After a failed register, the next try (the run loop's).
    public static let retryAfterFailure: Duration = .seconds(3600)

    public let target: Target
    /// The registration hosts push to (stored, kept through a failed refresh); nil until the relay first answered.
    public private(set) var credentials: PushRelayCredentials?
    /// True while a register is in flight.
    public private(set) var isRegistering = false
    /// The last register's failure (nil once one succeeds).
    public private(set) var relayFailure: PushRelayError?
    /// APNs refused to give a token (`didFailToRegisterForRemoteNotifications`); nil once a token arrives.
    public private(set) var apnsFailure: String?

    @ObservationIgnored private var token: Data?
    @ObservationIgnored private let secrets: any SecretStore
    @ObservationIgnored private let client: PushRelayClient
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let clock: any Clock<Duration>
    /// The register in flight; a second caller waits for it.
    @ObservationIgnored private var inFlight: Task<Void, Never>?

    public init(
        target: Target, secrets: any SecretStore, client: PushRelayClient, now: @escaping @Sendable () -> Date = Date.init,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.target = target
        self.secrets = secrets
        self.client = client
        self.now = now
        self.clock = clock
        if let data = try? secrets.get(Self.account), let stored = try? JSONDecoder().decode(PushRelayCredentials.self, from: data),
           PushRelay.isDeviceID(stored.id) {
            credentials = stored
            token = Data(hexString: stored.token)
        }
    }

    /// The id hosts push to, while it is registered for this build's relay, topic and sandbox.
    public var deviceID: String? {
        guard let credentials, Self.matches(credentials, target) else { return nil }
        return credentials.id
    }

    /// APNs gave a token (every launch): registers when it is new, or when one is due.
    public func tokenReceived(_ token: Data) async {
        self.token = token
        apnsFailure = nil
        await registerIfNeeded()
    }

    public func apnsFailed(_ message: String) {
        apnsFailure = message
    }

    /// Registers when nothing matching is stored, the token changed, or `refreshInterval` passed. Needs a token.
    public func registerIfNeeded() async {
        if let inFlight {
            await inFlight.value
            return
        }
        guard let token, isDue(token: token) else { return }
        let task = Task { await register(token: token) }
        inFlight = task
        await task.value
        inFlight = nil
    }

    /// Re-registers whenever one is due, for as long as the task runs (the app's lifetime).
    public func run() async {
        while !Task.isCancelled {
            do { try await clock.sleep(for: untilDue()) } catch { return }
            await registerIfNeeded()
        }
    }

    /// How long until the next register is due: the rest of the week, or `retryAfterFailure` after a failure or with
    /// nothing registered yet.
    func untilDue() -> Duration {
        guard relayFailure == nil, let credentials, Self.matches(credentials, target) else { return Self.retryAfterFailure }
        let elapsed = now().timeIntervalSince(credentials.registeredAt)
        let left = Self.refreshInterval - .seconds(max(0, elapsed))
        return max(left, .seconds(1))
    }

    private func isDue(token: Data) -> Bool {
        guard let credentials, Self.matches(credentials, target), credentials.token == token.lowercaseHex else { return true }
        return now().timeIntervalSince(credentials.registeredAt) >= Double(Self.refreshInterval.components.seconds)
    }

    private static func matches(_ credentials: PushRelayCredentials, _ target: Target) -> Bool {
        credentials.relay == target.relay && credentials.topic == target.topic && credentials.sandbox == target.sandbox
    }

    private func register(token: Data) async {
        isRegistering = true
        defer { isRegistering = false }
        // The same relay keeps the id; another relay never sees this one's secret.
        let earlier = credentials.flatMap { $0.relay == target.relay && $0.topic == target.topic ? $0 : nil }
        let request = PushRelayRegisterRequest(
            topic: target.topic, token: token.lowercaseHex, sandbox: target.sandbox, id: earlier?.id, secret: earlier?.secret)
        let answer: PushRelayRegistered
        do { answer = try await client.register(request) } catch {
            relayFailure = error
            return
        }
        let stored = PushRelayCredentials(
            relay: target.relay, id: answer.id, secret: answer.secret, topic: target.topic, sandbox: target.sandbox,
            token: request.token, registeredAt: now())
        // Not kept (keychain error): the next launch registers again with a new id; this one works until then.
        if let data = try? JSONEncoder().encode(stored) { try? secrets.set(data, for: Self.account) }
        relayFailure = nil
        credentials = stored
    }
}

extension Data {
    /// Bytes from lowercase or uppercase hex; nil for anything else.
    init?(hexString: String) {
        guard hexString.utf8.count.isMultiple(of: 2), hexString.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hexString.utf8.count / 2)
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
