import Foundation
import Observation

/// Each paired host's sessions waiting on the person (#1129), in App Group defaults: the notification extension records
/// a shown alert's count, the app a clear's and each connected host's live one; the app badge is the sum. A host removed
/// from the phone is dropped (`PushBadgeSync`).
///
/// One key per host (`PercolatorPushNeedsYou.<host id>` = `{count, at}`), so the app and the extension, writing from two
/// processes, never rewrite each other's hosts. `at` orders the writes: a push older than the stored count is ignored (a
/// silent clear can arrive after a newer alert); a live count always applies.
public struct PushBadgeCounts: @unchecked Sendable {
    public static let keyPrefix = "PercolatorPushNeedsYou."
    public static func key(_ host: String) -> String { keyPrefix + host }

    /// nil = memory-less (UI tests): reads nothing, keeps nothing.
    private let defaults: UserDefaults?

    public init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    private struct Entry {
        var count: Int
        var at: Date?
    }

    /// Host id -> count above zero; a malformed or negative entry reads as none.
    public var counts: [String: Int] {
        guard let defaults else { return [:] }
        var counts: [String: Int] = [:]
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.keyPrefix) {
            let host = String(key.dropFirst(Self.keyPrefix.count))
            if let count = entry(host)?.count, count > 0 { counts[host] = count }
        }
        return counts
    }

    public var total: Int { counts.values.reduce(0, +) }

    /// A push's count (an alert's or a clear's), unless the stored one is newer. Without `sentAt` (a clear from an older
    /// host) it applies and keeps the stored time.
    public func record(_ count: Int, host: String, sentAt: Date?) {
        let stored = entry(host)
        if let sentAt, let at = stored?.at, sentAt < at { return }
        write(Entry(count: count, at: sentAt ?? stored?.at), host: host)
    }

    /// The connected app's live count: always applies; stamped no earlier than the stored time, so a push sent before
    /// it never undoes it even when the host's clock runs ahead.
    public func set(_ count: Int, host: String, now: Date) {
        let at = max(now, entry(host)?.at ?? now)
        write(Entry(count: count, at: at), host: host)
    }

    public func remove(host: String) {
        defaults?.removeObject(forKey: Self.key(host))
    }

    /// Drops every host not in `hosts`.
    public func prune(keeping hosts: Set<String>) {
        guard let defaults else { return }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.keyPrefix) {
            if !hosts.contains(String(key.dropFirst(Self.keyPrefix.count))) { defaults.removeObject(forKey: key) }
        }
    }

    private func entry(_ host: String) -> Entry? {
        guard let raw = defaults?.dictionary(forKey: Self.key(host)), let count = raw["count"] as? Int else { return nil }
        return Entry(count: max(count, 0), at: (raw["at"] as? Double).map(Date.init(timeIntervalSince1970:)))
    }

    private func write(_ entry: Entry, host: String) {
        var value: [String: Any] = ["count": max(entry.count, 0)]
        if let at = entry.at { value["at"] = at.timeIntervalSince1970 }
        defaults?.set(value, forKey: Self.key(host))
    }
}

/// The connected app's side of the badge (#1129): each connected host's `DaemonStore.needsYouCount` written to
/// `PushBadgeCounts` (a host not connected keeps its last count: a push or clear updates it meanwhile), removed hosts
/// dropped, and the sum handed to `setBadge` after every change.
@MainActor
public final class PushBadgeSync {
    private let hosts: HostsStore
    private let counts: PushBadgeCounts
    private let setBadge: @MainActor (Int) -> Void
    private let now: () -> Date
    private var watch: Task<Void, Never>?

    public init(
        hosts: HostsStore, counts: PushBadgeCounts, now: @escaping () -> Date = Date.init,
        setBadge: @escaping @MainActor (Int) -> Void
    ) {
        self.hosts = hosts
        self.counts = counts
        self.now = now
        self.setBadge = setBadge
    }

    public func start() {
        guard watch == nil else { return }
        apply()
        let changes = Observations { @MainActor [weak self] in self?.inputs }
        watch = Task { [weak self] in
            for await _ in changes {
                guard let self else { return }
                apply()
            }
        }
    }

    public func stop() {
        watch?.cancel()
        watch = nil
    }

    /// Every remote host, with its live count while connected.
    private var inputs: [String: Int?] {
        var inputs: [String: Int?] = [:]
        for connection in hosts.remotes {
            guard let id = connection.remote?.id else { continue }
            if case .connected = connection.store.connection {
                inputs[id] = connection.store.needsYouCount
            } else {
                inputs[id] = .some(nil)
            }
        }
        return inputs
    }

    public func apply() {
        let inputs = inputs
        counts.prune(keeping: Set(inputs.keys))
        let now = now()
        for case (let id, let count?) in inputs { counts.set(count, host: id, now: now) }
        setBadge(counts.total)
    }
}
