import Foundation
import Observation
import PercolatorProtocol

/// The groups the person turns notification kinds on and off by (#1128; one list for every client: titles in
/// PercolatorUI `NotificationKindGroup.title`). Every `NotificationKind` but `test` (#1131: never filtered) is in exactly one.
public enum NotificationKindGroup: String, Codable, CaseIterable, Sendable {
    /// An agent waits on the person (approval, question, a site to allow), or the merge queue does.
    case needsYou
    /// A turn ended or an agent reported.
    case finished
    /// A usage limit was reached or reset.
    case limits
    /// A terminal's bell or alert.
    case terminal

    public var kinds: [NotificationKind] {
        switch self {
        case .needsYou: [.waiting, .browserApproval, .mergeQueueConsent, .mergeQueuePaused, .mergeQueueReturned]  // the wire kind stays; an older daemon may still send it
        case .finished: [.finished, .stopped, .reportedDone, .reportedBlocked, .reportedFailed, .reportedHandoff]
        case .limits: [.limitReached, .limitReset]
        case .terminal: [.terminal]
        }
    }

    /// On until the person turns them off (ADR 0033): all but terminal alerts.
    public static let defaults: Set<NotificationKindGroup> = [.needsYou, .finished, .limits]
}

/// The phone's push settings (#1128): master switch, kind groups, muted hosts. Stored in App Group defaults, so the
/// notification extension reads the same.
public struct PushSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var groups: Set<NotificationKindGroup>
    /// Host ids (`RemoteHost.id`) the person muted; registered with `muted: true` (the host sends nothing).
    public var mutedHosts: Set<String>

    public init(enabled: Bool = true, groups: Set<NotificationKindGroup> = NotificationKindGroup.defaults, mutedHosts: Set<String> = []) {
        self.enabled = enabled
        self.groups = groups
        self.mutedHosts = mutedHosts
    }

    /// The kinds hosts push, in `NotificationKind.allCases` order.
    public var kinds: [NotificationKind] {
        let wanted = Set(groups.flatMap(\.kinds))
        return NotificationKind.allCases.filter(wanted.contains)
    }

    /// The kinds a host notifies while the app is open (#438): the chosen groups' kinds, none for a muted host. The
    /// master switch is push's own.
    public func connectedKinds(host id: String) -> Set<NotificationKind> {
        mutedHosts.contains(id) ? [] : Set(groups.flatMap(\.kinds))
    }

    /// Person approvals (no `NotificationKind`) notify with Needs you, unless the host is muted.
    public func notifiesPersonApprovals(host id: String) -> Bool {
        groups.contains(.needsYou) && !mutedHosts.contains(id)
    }

    private enum CodingKeys: String, CodingKey { case enabled, groups, mutedHosts }

    /// Missing fields take their defaults, unknown groups are dropped: older and newer builds share the defaults.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        if let raw = try? container.decodeIfPresent([String].self, forKey: .groups) {
            groups = Set(raw.compactMap(NotificationKindGroup.init(rawValue:)))
        } else {
            groups = NotificationKindGroup.defaults
        }
        mutedHosts = Set((try? container.decodeIfPresent([String].self, forKey: .mutedHosts)) ?? [])
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(groups.map(\.rawValue).sorted(), forKey: .groups)
        try container.encode(mutedHosts.sorted(), forKey: .mutedHosts)
    }
}

/// `PushSettings` kept in a defaults suite (iOS: the App Group's). Nil defaults = memory only (UI tests, previews).
@MainActor @Observable
public final class PushSettingsStore {
    public nonisolated static let key = "PercolatorPushSettings"

    public var value: PushSettings {
        didSet {
            guard value != oldValue, let defaults, let data = try? JSONEncoder().encode(value) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults?

    public init(defaults: UserDefaults?) {
        self.defaults = defaults
        value = Self.read(from: defaults)
    }

    /// The stored settings (defaults when none or unreadable); the notification extension reads them off the main actor.
    public nonisolated static func read(from defaults: UserDefaults?) -> PushSettings {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(PushSettings.self, from: $0) } ?? PushSettings()
    }

    public func setMuted(_ muted: Bool, host id: String) {
        if muted { value.mutedHosts.insert(id) } else { value.mutedHosts.remove(id) }
    }

    public func set(_ group: NotificationKindGroup, on: Bool) {
        if on { value.groups.insert(group) } else { value.groups.remove(group) }
    }

    /// Forgets a removed host's mute.
    public func forget(host id: String) { value.mutedHosts.remove(id) }
}
