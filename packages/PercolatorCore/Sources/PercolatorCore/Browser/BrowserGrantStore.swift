import Foundation
import os
import PercolatorProtocol

/// Per-project browser site grants (#321), kept in `<home>/browser-grants.json` as
/// `{"version":1,"grants":{"<project path>":{"<site>":"allow"|"deny"}}}`. Keys are exact site strings (callers
/// canonicalize); project paths match exactly. No cache: every call reads the file. Reads are tolerant (a bad entry is
/// dropped alone and logged); a file of a newer `version`, malformed or wrong-shape JSON, an unreadable or oversized file reads as empty and is
/// never overwritten (decisions made meanwhile live in an in-memory overlay for the run); write failures are logged, never thrown.
actor BrowserGrantStore {
    /// Its executor (#761): every grant change rewrites the file synchronously, so the actor runs on a queue of its own, never a cooperative-pool thread
    /// (`BlockingIO`).
    static let queueLabel = "dev.percolator.daemon.browser-grants"
    private let queue = DispatchSerialQueue(label: queueLabel, qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    static let logger = Logger(subsystem: "dev.percolator.daemon", category: "browser-grants")
    static let version = 1
    static let maxFileBytes = 4 * 1024 * 1024
    private static let maxSite = 253
    private static let maxProject = 4096

    private enum Loaded {
        /// `damaged`: projects with an entry that was dropped.
        case grants([String: [String: BrowserSiteDecision]], damaged: Set<String> = [])
        case leaveAlone
    }

    private struct File: Encodable {
        var version: Int
        var grants: [String: [String: BrowserSiteDecision]]
    }

    private let url: URL
    /// Decisions made while the file can't be used (`leaveAlone`): they hold for this run, are merged over the file's
    /// grants, and never reach disk.
    private var overlay: [String: [String: BrowserSiteDecision]] = [:]

    init(url: URL) { self.url = url }

    /// False while the file is unusable (newer, corrupt, oversized, unreadable): decisions last this run only.
    func isPersisted() -> Bool {
        if case .grants = load() { return true }
        return false
    }

    func decision(project: String, site: String) -> BrowserSiteDecision? {
        if let held = overlay[project]?[site] { return held }
        guard case let .grants(all, _) = load() else { return nil }
        return all[project]?[site]
    }

    /// The saved decision for `site` (a Deny of any `broader` key overrides it) and whether everything saved for the
    /// project was readable (#962: else a Deny may be hidden), both from one read of the file.
    func lookup(project: String, site: String, broader: [String]) -> (decision: BrowserSiteDecision?, complete: Bool) {
        var saved: [String: BrowserSiteDecision] = [:]
        var complete = false
        if case let .grants(all, damaged) = load() {
            saved = all[project] ?? [:]
            complete = !damaged.contains(project)
        }
        saved.merge(overlay[project] ?? [:]) { _, held in held }
        let denied = broader.contains { saved[$0] == .deny }
        return (denied ? .deny : saved[site], complete)
    }

    func hasGrants(project: String) -> Bool {
        if !(overlay[project]?.isEmpty ?? true) { return true }
        guard case let .grants(all, _) = load() else { return false }
        return !(all[project]?.isEmpty ?? true)
    }

    /// The project's grants sorted by site.
    func grants(project: String) -> [BrowserSiteGrant] {
        var merged: [String: BrowserSiteDecision] = [:]
        if case let .grants(all, _) = load() { merged = all[project] ?? [:] }
        merged.merge(overlay[project] ?? [:]) { _, held in held }
        return merged.map { BrowserSiteGrant(site: $0.key, decision: $0.value) }.sorted { $0.site < $1.site }
    }

    func set(project: String, site: String, _ decision: BrowserSiteDecision) {
        guard case .grants(var all, _) = load() else {
            overlay[project, default: [:]][site] = decision
            return
        }
        overlay[project]?[site] = nil
        all[project, default: [:]][site] = decision
        save(all)
    }

    func revoke(project: String, site: String) {
        overlay[project]?[site] = nil
        if overlay[project]?.isEmpty == true { overlay[project] = nil }
        guard case .grants(var all, _) = load(), var sites = all[project], sites[site] != nil else { return }
        sites[site] = nil
        all[project] = sites.isEmpty ? nil : sites
        save(all)
    }

    func removeProject(_ project: String) {
        overlay[project] = nil
        guard case .grants(var all, _) = load(), all[project] != nil else { return }
        all[project] = nil
        save(all)
    }

    private func load() -> Loaded {
        guard FileManager.default.fileExists(atPath: url.path) else { return .grants([:]) }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
        if let size, size > Self.maxFileBytes {
            Self.logger.error("browser-grants.json is \(size, privacy: .public) bytes; leaving it alone")
            return .leaveAlone
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .grants([:])
        } catch {
            Self.logger.error("Couldn't read browser grants, leaving the file alone: \(error.localizedDescription, privacy: .public)")
            return .leaveAlone
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            Self.logger.error("browser-grants.json isn't valid JSON; leaving it alone")
            return .leaveAlone
        }
        guard let root = object as? [String: Any], let version = root["version"] as? Int, version >= Self.version else {
            Self.logger.error("browser-grants.json has an unknown shape or version; leaving it alone")
            return .leaveAlone
        }
        if version > Self.version {
            Self.logger.error("browser-grants.json is from a newer Percolator; leaving it alone")
            return .leaveAlone
        }
        guard let projects = root["grants"] as? [String: Any] else {
            Self.logger.error("browser-grants.json has no grants object; leaving it alone")
            return .leaveAlone
        }
        var result: [String: [String: BrowserSiteDecision]] = [:]
        var dropped = 0
        var damaged: Set<String> = []
        for (project, value) in projects {
            guard !project.isEmpty, project.utf8.count <= Self.maxProject, let sites = value as? [String: Any] else {
                dropped += 1
                damaged.insert(project)
                Self.logger.error("Dropping a browser grants project entry (path \(project.utf8.count, privacy: .public) bytes)")
                continue
            }
            var kept: [String: BrowserSiteDecision] = [:]
            for (site, raw) in sites {
                guard !site.isEmpty, site.utf8.count <= Self.maxSite, let text = raw as? String,
                      let decision = BrowserSiteDecision(rawValue: text) else {
                    dropped += 1
                    damaged.insert(project)
                    Self.logger.error("Dropping a browser grant (project \(project, privacy: .public), site \(site.utf8.count, privacy: .public) bytes)")
                    continue
                }
                kept[site] = decision
            }
            if !kept.isEmpty { result[project] = kept }
        }
        if dropped > 0 { Self.logger.error("Dropped \(dropped, privacy: .public) unreadable browser grant entries; the next write removes them") }
        return .grants(result, damaged: damaged)
    }

    /// Written to a temp file created 0600 and renamed over the target: never readable by others, never half-written.
    private func save(_ grants: [String: [String: BrowserSiteDecision]]) {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PercolatorJSON.encoder().encode(File(version: Self.version, grants: grants))
            let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            var failure: (any Error)?
            do {
                try data.withUnsafeBytes { raw in
                    var offset = 0
                    while offset < raw.count {
                        let written = write(fd, raw.baseAddress! + offset, raw.count - offset)
                        if written < 0 {
                            if errno == EINTR { continue }
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        offset += written
                    }
                }
            } catch { failure = error }
            close(fd)
            if let failure { throw failure }
            guard rename(temp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            Self.logger.error("Couldn't write browser grants: \(error.localizedDescription, privacy: .public)")
        }
    }
}
