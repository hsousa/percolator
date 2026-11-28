import Foundation
import os
import PercolatorProtocol
import Slots
import SlotsClient

/// The daemon's own xcslot store (ADR 0030): `XCSLOT_HOME=<home>/xcslot` and its private simulator prefix, set on every
/// launch (`Daemon.baseEnvironments`) and in the environment every store reader here gets, so the daemon and its agents'
/// `xcslot` runs always meet in one store, never another home's.
enum XcslotHome {
    static let homeVariable = "XCSLOT_HOME"

    /// Release `ptr-` (its names from before ADR 0030 keep matching), Debug `ptr-dev-`: a side-by-side pair never
    /// shares a private simulator.
    static func simPrefix(debug: Bool = PercolatorHome.isDebugBuild) -> String { debug ? "ptr-dev-" : "ptr-" }

    /// `environment` with this home's store and prefix, replacing inherited ones (a daemon started from another home's
    /// terminal inherits that home's).
    static func applying(to environment: [String: String], home: URL, debug: Bool = PercolatorHome.isDebugBuild) -> [String: String] {
        var environment = environment
        environment[homeVariable] = home.path
        environment[SimDestination.prefixVariable] = simPrefix(debug: debug)
        return environment
    }

    /// What `sim …` calls get: a daemon on a scripted simctl (`Daemon(simctl:)`, DEBUG `PERCOLATOR_SIMCTL`) gives xcslot
    /// an `xcrun` that doesn't exist, so it never creates, deletes or shuts down a real device (nothing listed = nothing
    /// known). The script takes simctl's argv, xcslot's `XCSLOT_XCRUN` xcrun's: not interchangeable. One set already
    /// (a test's fake xcrun) stays.
    static func simRegistry(environment: [String: String], scriptedSimctl: Bool) -> [String: String] {
        guard scriptedSimctl, environment["XCSLOT_XCRUN"] == nil else { return environment }
        var environment = environment
        environment["XCSLOT_XCRUN"] = "/nonexistent/percolator-scripted-simctl/xcrun"
        return environment
    }
}

/// The cut-over (ADR 0030): the first start with a per-home store copies the old shared store's `sims.json` entries
/// owned by this home's checkouts, so their private simulators stay looked after (expired, deleted with the checkout;
/// Release also reuses them: Debug's names now differ). Each entry goes to one home only: a simulator in two stores is
/// expired or shut down by one while the other uses it. History, timelines and priorities start empty; the old store is
/// only read (its running jobs finish there).
enum XcslotSimImport {
    /// `<home>/xcslot/sims-imported`, beside the store: written once the import is done.
    static let markerName = "sims-imported"

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "slots")

    /// nil = nothing done: already imported (marker), or xcslot couldn't write this home's registry (no marker: the next
    /// start tries again). Else how many entries were added (0 for a missing or unreadable old registry, or when `old` is
    /// this store). Entries already there are never duplicated (`xcslot sim import`, #1060).
    static func run(from old: URL, into registry: any SimulatorRegistry, marker: URL, roots: [String]) async -> Int? {
        guard await BlockingIO.runToCompletion({ !FileManager.default.fileExists(atPath: marker.path) }) else { return nil }
        let roots = roots.filter { $0.hasPrefix("/") }
        var added = 0
        if !roots.isEmpty {
            switch await registry.call(.importing(from: old.path, inside: roots), as: SlotsSimImported.self) {
            case .success(let imported): added = imported.added
            case .failure(let error):
                // A stop kills xcslot mid-import: not a failure worth logging.
                if !Task.isCancelled { logger.error("simulator registry import failed: \(error.message, privacy: .public)") }
                return nil
            }
        }
        // Cancelled (daemon stop) while xcslot ran: no marker, the next start asks again (nothing is imported twice).
        if Task.isCancelled { return nil }
        let failure = await BlockingIO.runToCompletion { () -> String? in
            do {
                try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: marker, options: .atomic)
                return nil
            } catch { return "\(error)" }
        }
        // Imported anyway; the next start imports nothing twice.
        if let failure { logger.error("simulator registry import marker not written: \(failure, privacy: .public)") }
        if added > 0 { logger.info("imported \(added) simulators from \(old.path, privacy: .public)") }
        return added
    }

    /// Where the import reads: the store the daemon's own env names (launchd's: the shared default), unless that is a
    /// Percolator home's (`shims/` or the marker inside: a daemon started from another home's terminal), then the default.
    static func source(environment: [String: String]) -> URL {
        if let home = environment[XcslotHome.homeVariable], !home.isEmpty {
            let folder = URL(fileURLWithPath: home, isDirectory: true)
            // `PercolatorPaths.xcslotShims` and `xcslotHome/<markerName>`.
            let isHome = ["shims", markerName].contains {
                FileManager.default.fileExists(atPath: folder.appending(path: $0).path)
            }
            if isHome { return SlotStore.defaultRoot(environment: [:]) }
        }
        return SlotStore.defaultRoot(environment: environment)
    }

    /// What this home owns, canonical: `home` (its worktree pools) and its sessions' worktrees (archived too: the ownerless
    /// sweep then deletes their simulators); Release also its projects and root sessions. Debug shares those with Release
    /// (both opened the repo), so they go to Release alone.
    static func roots(sessions: [Session], projects: [Project], home: URL, debug: Bool = PercolatorHome.isDebugBuild) -> [String] {
        let projectsByID = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let worktrees = sessions.compactMap { session -> String? in
            guard case .worktree = session.workspace, let project = projectsByID[session.projectID] else { return nil }
            return session.workspace(in: project).canonicalized.path
        }
        let shared = debug ? [] : projects.map { URL(fileURLWithPath: $0.path, isDirectory: true).canonicalized.path }
        return shared + worktrees + [home.canonicalized.path]
    }
}
