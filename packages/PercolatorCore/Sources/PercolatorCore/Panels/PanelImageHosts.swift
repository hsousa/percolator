import Foundation
import os
import PercolatorProtocol
internal import PercolatorStore
import Synchronization

/// A panel as its image permission and its cached pictures are kept: by name in its scope.
struct PanelImageKey: Hashable, Sendable {
    var scope: PanelScope
    var panel: String
}

/// The hosts the person lets each panel's images load from (ADR 0071): `panelImageHost` rows, one per panel. Reads come from
/// memory; `set` writes the row first. Without a database (or with an unreadable row) nothing is allowed.
final class PanelImageHosts: Sendable {
    static let maxHosts = 200
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "panelImage")

    private let database: DaemonDatabase?
    private let allowed: Mutex<[PanelImageKey: Set<String>]>

    /// Synchronous reads: call off the cooperative pool.
    init(database: DaemonDatabase?, host: HostID) {
        self.database = database
        var found: [PanelImageKey: Set<String>] = [:]
        do {
            for row in try database?.entities(.panelImageHost) ?? [] {
                guard let hosts = try? JSONDecoder().decode([String].self, from: row.json) else { continue }
                let scope: PanelScope = row.owner.isEmpty ? .host : .project(ProjectID(host: host, local: row.owner))
                found[PanelImageKey(scope: scope, panel: row.id)] = Set(hosts.filter(PanelImageAddress.isValid(host:)))
            }
        } catch {
            Self.logger.error("Couldn't read the panels' image hosts: \(String(describing: error), privacy: .public)")
        }
        allowed = Mutex(found)
    }

    func hosts(of key: PanelImageKey) -> [String] { allowed.withLock { ($0[key] ?? []).sorted() } }

    func allows(_ host: String, for key: PanelImageKey) -> Bool { allowed.withLock { $0[key]?.contains(host) == true } }

    /// Synchronous write: call off the cooperative pool.
    func set(_ host: String, allowed isAllowed: Bool, for key: PanelImageKey) throws {
        guard let database else { throw ProtocolError.databaseUnavailable }
        try allowed.withLock { allowed in
            var hosts = allowed[key] ?? []
            if isAllowed { hosts.insert(host) } else { hosts.remove(host) }
            guard hosts != allowed[key] ?? [] else { return }
            guard hosts.count <= Self.maxHosts else {
                throw ProtocolError(code: .invalidRequest, message: "A panel's images load from at most \(Self.maxHosts) hosts: remove one in its settings")
            }
            let row = EntityRow(owner: Self.owner(of: key.scope), id: key.panel, json: try JSONEncoder().encode(hosts.sorted()))
            try database.writeEntities { writer in
                if hosts.isEmpty { try writer.delete(.panelImageHost, owner: row.owner, id: row.id) } else { try writer.put(row, in: .panelImageHost) }
            }
            allowed[key] = hosts.isEmpty ? nil : hosts
        }
    }

    /// The project was removed; its rows go with it (`SessionManager.forgetProjectRows`).
    func forget(project: ProjectID) {
        allowed.withLock { $0 = $0.filter { $0.key.scope != .project(project) } }
    }

    private static func owner(of scope: PanelScope) -> String {
        switch scope {
        case .host: ""
        case .project(let id): id.local
        }
    }
}

/// Pictures already fetched, in memory only: the least recently shown go first past `limit` bytes.
struct PanelImageCache {
    struct Key: Hashable, Sendable {
        var panel: PanelImageKey
        var url: String
    }

    static let defaultLimit = 64 * 1024 * 1024

    private let limit: Int
    private var entries: [Key: (data: Data, used: UInt64)] = [:]
    private var clock: UInt64 = 0
    private(set) var bytes = 0

    init(limit: Int = defaultLimit) { self.limit = limit }

    mutating func data(for key: Key) -> Data? {
        guard let entry = entries[key] else { return nil }
        clock += 1
        entries[key]?.used = clock
        return entry.data
    }

    mutating func store(_ data: Data, for key: Key) {
        remove { $0 == key }
        guard data.count <= limit else { return }
        clock += 1
        entries[key] = (data, clock)
        bytes += data.count
        while bytes > limit, let oldest = entries.min(by: { $0.value.used < $1.value.used })?.key { remove { $0 == oldest } }
    }

    mutating func remove(where isGone: (Key) -> Bool) {
        for key in entries.keys.filter(isGone) { bytes -= entries.removeValue(forKey: key)?.data.count ?? 0 }
    }
}
