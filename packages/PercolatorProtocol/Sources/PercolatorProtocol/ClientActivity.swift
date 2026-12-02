import Foundation

/// How present the person is at a client (#1127, ADR 0033 away routing).
public enum ClientActivityState: String, Codable, CaseIterable, Sendable {
    /// Input within the last `ClientActivityRules.idleAfter` (Mac; re-sent every `refreshEvery` while it lasts), or the
    /// app came to the foreground (iOS).
    case active
    /// No input for `ClientActivityRules.idleAfter` or longer.
    case idle
    /// The screen is locked.
    case locked
    /// The app went to the background (iOS, #1196): its link stays open while it is suspended, but the person isn't
    /// looking at it. Added in 163.
    case background
}

/// `client.activity`: what a client reports about the person in front of it (#1127) -> `.accepted`. Mac clients send it
/// once after connecting and on every change (coarse: active, idle, locked, permission); iOS sends `active` when it comes
/// to the foreground. The host keeps it per connection, in memory only, and asks it before pushing to a phone. Added in 161.
public struct ClientActivityParams: Codable, Hashable, Sendable {
    public var state: ClientActivityState
    /// Whole seconds without input when sent (idle, locked): relative, so the host never compares another Mac's clock
    /// with its own. Nil = unknown (counted from when the host heard it). Malformed or negative -> nil.
    public var idleSeconds: Int?
    /// Whether this client may show notifications (false only when the person denied them); nil = unknown (allowed).
    /// Malformed -> nil.
    public var notificationsAllowed: Bool?

    public init(state: ClientActivityState, idleSeconds: Int? = nil, notificationsAllowed: Bool? = nil) {
        self.state = state
        self.idleSeconds = idleSeconds
        self.notificationsAllowed = notificationsAllowed
    }

    private enum CodingKeys: String, CodingKey { case state, idleSeconds, notificationsAllowed }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(ClientActivityState.self, forKey: .state)
        idleSeconds = ((try? container.decodeIfPresent(Int.self, forKey: .idleSeconds)) ?? nil).flatMap { $0 >= 0 ? $0 : nil }
        notificationsAllowed = (try? container.decodeIfPresent(Bool.self, forKey: .notificationsAllowed)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(state, forKey: .state)
        try container.encodeIfPresent(idleSeconds, forKey: .idleSeconds)
        try container.encodeIfPresent(notificationsAllowed, forKey: .notificationsAllowed)
    }
}

/// The reporting timings (#1127), shared by the Mac reporter (Client `ClientActivityReporter`) and the host's gate.
public enum ClientActivityRules {
    /// No input this long: `idle`.
    public static let idleAfter: Duration = .seconds(30)
    /// An `active` client re-reports this often while input continues.
    public static let refreshEvery: Duration = .seconds(60)
    /// How often the Mac samples.
    public static let pollInterval: Duration = .seconds(5)
    /// An `active` report not refreshed for this long (two refreshes missed: asleep, hung, half-open link) counts as
    /// idle since it was heard.
    public static let activeStaleAfter: Duration = refreshEvery * 2 + pollInterval * 6
}

/// THE away settings rule (`push.awayAfterMinutes`, `push.lockCountsAsAway`) for daemon and clients (#1127).
public enum PushAwayRules {
    /// Minutes without input on every Mac before a phone gets pushes.
    public static let defaultMinutes = 2
    public static let minutesRange = 1...60
    /// Whether a locked Mac is away at once for needs-you kinds.
    public static let defaultLockCountsAsAway = true

    /// `minutes` clamped to `minutesRange`; nil -> the default.
    public static func resolved(minutes: Int?) -> Int {
        min(max(minutes ?? defaultMinutes, minutesRange.lowerBound), minutesRange.upperBound)
    }
}
