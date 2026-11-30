import Foundation
import os
import PercolatorProtocol
internal import PercolatorStore

/// Per-project browser site grants (#321), one database row per project path and site, its json `"allow"` or `"deny"`.
/// Keys are exact site strings (callers canonicalize); project paths match exactly. No cache: every call reads the
/// rows. Reads are tolerant (a bad entry is dropped alone and logged, and the next write of its project removes it);
/// without a database, or when it can't be read, there are no grants and nothing is written. Decisions and revocations
/// made meanwhile, or whose write fails, hold in memory for the run and go out with the project's next successful
/// write; write failures are logged, never thrown.
actor BrowserGrantStore {
    /// Its executor (#761): every grant change writes the database synchronously, so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.browser-grants"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let logger = Logger(subsystem: "dev.percolator.daemon", category: "browser-grants")
    private static let maxSite = 253
    private static let maxProject = 4096

    private struct Loaded {
        var grants: [String: BrowserSiteDecision] = [:]
        /// An entry of the project was dropped.
        var damaged = false
    }

    private let database: DaemonDatabase?
    /// What the database couldn't take, merged over the stored grants: a site's decision, nil for a revoked one.
    private var overlay: [String: [String: BrowserSiteDecision?]] = [:]
    /// Removed projects whose rows couldn't be deleted: the stored ones no longer count.
    private var dropped: Set<String> = []

    init(database: DaemonDatabase?) { self.database = database }

    /// False while the grants can't be read: decisions last this run only.
    func isPersisted() -> Bool { load(project: "") != nil }

    func decision(project: String, site: String) -> BrowserSiteDecision? {
        if let held = overlay[project]?[site] { return held }
        return load(project: project)?.grants[site]
    }

    /// The saved decision for `site` (a Deny of any `broader` key overrides it) and whether everything saved for the
    /// project was readable (#962: else a Deny may be hidden), both from one read.
    func lookup(project: String, site: String, broader: [String]) -> (decision: BrowserSiteDecision?, complete: Bool) {
        let loaded = load(project: project)
        let saved = merged(project: project, over: loaded)
        let denied = broader.contains { saved[$0] == .deny }
        return (denied ? .deny : saved[site], loaded.map { !$0.damaged } ?? false)
    }

    func hasGrants(project: String) -> Bool {
        !merged(project: project, over: load(project: project)).isEmpty
    }

    /// The project's grants sorted by site.
    func grants(project: String) -> [BrowserSiteGrant] {
        merged(project: project, over: load(project: project))
            .map { BrowserSiteGrant(site: $0.key, decision: $0.value) }.sorted { $0.site < $1.site }
    }

    func set(project: String, site: String, _ decision: BrowserSiteDecision) {
        change(project: project, site: site, to: decision)
    }

    func revoke(project: String, site: String) {
        let loaded = load(project: project)
        // Nothing stored or held for it: no write.
        if let loaded, loaded.grants[site] == nil, overlay[project]?[site] == nil { return }
        change(project: project, site: site, to: nil)
    }

    func removeProject(_ project: String) {
        overlay[project] = nil
        if save(project: project, [:]) {
            dropped.remove(project)
        } else {
            dropped.insert(project)
        }
    }

    /// Writes the change with everything held for the project; holds it when that fails.
    private func change(project: String, site: String, to decision: BrowserSiteDecision?) {
        overlay[project, default: [:]].updateValue(decision, forKey: site)
        guard let loaded = load(project: project),
              save(project: project, merged(project: project, over: loaded)) else { return }
        overlay[project] = nil
        dropped.remove(project)
    }

    private func merged(project: String, over loaded: Loaded?) -> [String: BrowserSiteDecision] {
        var grants = loaded?.grants ?? [:]
        for (site, held) in overlay[project] ?? [:] { grants[site] = held }
        return grants
    }

    /// The project's usable entries; nil when they can't be read.
    private func load(project: String) -> Loaded? {
        guard let database else { return nil }
        let rows: [EntityRow]
        do {
            rows = try database.entities(.browserGrant, owner: project)
        } catch {
            Self.logger.error("Couldn't read browser grants: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        var loaded = Loaded()
        guard !dropped.contains(project) else { return loaded }
        let usableProject = !project.isEmpty && project.utf8.count <= Self.maxProject
        let decoder = PercolatorJSON.decoder()
        for row in rows {
            guard usableProject, !row.id.isEmpty, row.id.utf8.count <= Self.maxSite,
                  let decision = try? decoder.decode(BrowserSiteDecision.self, from: row.json) else {
                loaded.damaged = true
                Self.logger.error("Dropping a browser grant (project \(project, privacy: .public), site \(row.id.utf8.count, privacy: .public) bytes)")
                continue
            }
            loaded.grants[row.id] = decision
        }
        return loaded
    }

    /// Replaces the project's rows with `sites`, in one transaction. False when nothing was written.
    private func save(project: String, _ sites: [String: BrowserSiteDecision]) -> Bool {
        guard let database else { return false }
        do {
            let encoder = PercolatorJSON.encoder()
            let rows = try sites.sorted { $0.key < $1.key }.map {
                EntityRow(owner: project, id: $0.key, json: try encoder.encode($0.value))
            }
            try database.writeEntities { try $0.replace(.browserGrant, owner: project, with: rows) }
            return true
        } catch {
            Self.logger.error("Couldn't write browser grants: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
