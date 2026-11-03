import Foundation
import Observation
import os
import PercolatorProtocol

/// This client's recently visited pages per host and project (#255), listed by a new browser tab. Client-local (never
/// sent to a daemon), kept in a small JSON file next to `windows.json`.
@MainActor @Observable
public final class BrowserRecents {
    public struct Entry: Codable, Hashable, Sendable {
        public var url: String
        public var title: String?
        public var visitedAt: Date

        public init(url: String, title: String?, visitedAt: Date) {
            self.url = url
            self.title = title
            self.visitedAt = visitedAt
        }
    }

    public static let perProject = 10
    public static let maxProjects = 200
    private static let logger = Logger(subsystem: "dev.percolator.app", category: "browser")

    private struct File: Codable {
        var version = 1
        var projects: [String: [Entry]] = [:]
    }

    private let file: URL?
    private let now: @Sendable () -> Date
    private var projects: [String: [Entry]]

    /// `file` nil keeps everything in memory. A missing or unreadable file starts empty (replaced on the next visit).
    public init(file: URL?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.file = file
        self.now = now
        projects = Self.load(file) ?? [:]
    }

    /// Nil for a missing file (nothing to log) and for one that can't be read or decoded (logged).
    private static func load(_ file: URL?) -> [String: [Entry]]? {
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            return try JSONDecoder().decode(File.self, from: Data(contentsOf: file)).projects
        } catch {
            logger.error("Couldn't read recent pages, starting empty: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// `<host>\n<project>`: a project id alone isn't unique across hosts (`HostID` is derived from the host name).
    public static func key(host: HostRef, project: ProjectID) -> String { "\(host.rawValue)\n\(project)" }

    /// Newest first, at most `perProject`.
    public func entries(host: HostRef, project: ProjectID) -> [Entry] {
        projects[Self.key(host: host, project: project)] ?? []
    }

    /// A page this client showed (a commit, or its title arriving). http(s) only; the same URL moves to the front and keeps
    /// its known title when this visit has none.
    public func record(url: String, title: String?, host: HostRef, project: ProjectID) {
        guard BrowserURL.isWeb(url) else { return }
        let key = Self.key(host: host, project: project)
        var list = projects[key] ?? []
        let cleaned = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = list.first { $0.url == url }
        let kept = (cleaned?.isEmpty == false ? cleaned : nil) ?? previous?.title
        if let first = list.first, first.url == url, first.title == kept { return }
        list.removeAll { $0.url == url }
        list.insert(Entry(url: url, title: kept, visitedAt: now()), at: 0)
        projects[key] = Array(list.prefix(Self.perProject))
        if projects.count > Self.maxProjects,
           let stalest = projects.min(by: { ($0.value.first?.visitedAt ?? .distantPast) < ($1.value.first?.visitedAt ?? .distantPast) })?.key {
            projects[stalest] = nil
        }
        save()
    }

    private func save() {
        guard let file else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(File(projects: projects)).write(to: file, options: .atomic)
        } catch {
            Self.logger.error("Couldn't save recent pages: \(error.localizedDescription, privacy: .public)")
        }
    }
}
