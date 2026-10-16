import Foundation
import os
import PercolatorProtocol

/// Something `StateStore.load()` skipped or set aside.
public struct StateIssue: Sendable, Equatable {
    public var file: String
    public var message: String
}

public enum StateError: Error, Equatable, Sendable {
    case unknownProject(ProjectID)
}

/// Daemon-owned metadata for projects and sessions, persisted per project as versioned JSON.
/// Writes hit disk before memory, so a failed write never leaves memory ahead of disk.
public actor StateStore {
    /// Bump only for changes older daemons can't read; additive fields must decode with defaults.
    public static let schemaVersion = 1

    private struct ProjectFile: Codable {
        var version: Int
        var project: Project
    }

    private struct SessionsFile: Codable {
        var version: Int
        var sessions: [Session]
    }

    private struct VersionProbe: Decodable {
        var version: Int
    }

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "state")

    private let paths: PercolatorPaths
    private var projectsByID: [ProjectID: Project] = [:]
    private var sessionsByID: [SessionID: Session] = [:]

    public init(paths: PercolatorPaths) {
        self.paths = paths
    }

    /// Loads every readable project. Unreadable files are quarantined and files from a newer schema are
    /// skipped; neither stops the rest from loading.
    @discardableResult
    public func load() throws -> [StateIssue] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: paths.projectsRoot.path) else { return [] }
        var issues: [StateIssue] = []
        for directory in try fileManager.contentsOfDirectory(at: paths.projectsRoot, includingPropertiesForKeys: nil) {
            let projectURL = directory.appending(path: "project.json")
            guard fileManager.fileExists(atPath: projectURL.path),
                  let projectFile: ProjectFile = read(projectURL, issues: &issues) else { continue }
            let project = projectFile.project
            projectsByID[project.id] = project
            let sessionsURL = directory.appending(path: "sessions.json")
            guard fileManager.fileExists(atPath: sessionsURL.path),
                  let sessionsFile: SessionsFile = read(sessionsURL, issues: &issues) else { continue }
            for session in sessionsFile.sessions {
                guard session.projectID == project.id else {
                    issues.append(StateIssue(file: sessionsURL.path, message: "Session \(session.id) belongs to project \(session.projectID); skipped"))
                    continue
                }
                sessionsByID[session.id] = session
            }
        }
        for issue in issues {
            Self.logger.warning("\(issue.file, privacy: .public): \(issue.message, privacy: .public)")
        }
        return issues
    }

    private func read<T: Decodable>(_ url: URL, issues: inout [StateIssue]) -> T? {
        let decoder = PercolatorJSON.decoder()
        do {
            let data = try Data(contentsOf: url)
            if let probe = try? decoder.decode(VersionProbe.self, from: data), probe.version > Self.schemaVersion {
                issues.append(StateIssue(file: url.path, message: "Written by a newer percolatord (schema \(probe.version)); skipped"))
                return nil
            }
            return try decoder.decode(T.self, from: data)
        } catch {
            let quarantine = url.deletingLastPathComponent()
                .appending(path: "\(url.lastPathComponent).corrupt-\(Int(Date().timeIntervalSince1970))")
            try? FileManager.default.moveItem(at: url, to: quarantine)
            issues.append(StateIssue(file: url.path, message: "Unreadable (\(error.localizedDescription)); moved to \(quarantine.lastPathComponent)"))
            return nil
        }
    }

    public var projects: [Project] {
        projectsByID.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func project(_ id: ProjectID) -> Project? {
        projectsByID[id]
    }

    public func session(_ id: SessionID) -> Session? {
        sessionsByID[id]
    }

    public func sessions(in projectID: ProjectID) -> [Session] {
        sessionsByID.values.filter { $0.projectID == projectID }.sorted { $0.createdAt < $1.createdAt }
    }

    public var snapshot: Snapshot {
        Snapshot(projects: projects, sessions: sessionsByID.values.sorted { $0.createdAt < $1.createdAt })
    }

    public func save(_ project: Project) throws {
        try write(ProjectFile(version: Self.schemaVersion, project: project), to: projectFile(project.id))
        projectsByID[project.id] = project
    }

    public func save(_ session: Session) throws {
        guard projectsByID[session.projectID] != nil else { throw StateError.unknownProject(session.projectID) }
        let siblings = sessionsByID.values.filter { $0.projectID == session.projectID && $0.id != session.id }
        let sessions = (siblings + [session]).sorted { $0.createdAt < $1.createdAt }
        try write(SessionsFile(version: Self.schemaVersion, sessions: sessions), to: sessionsFile(session.projectID))
        sessionsByID[session.id] = session
    }

    private func projectFile(_ id: ProjectID) -> URL {
        paths.projectDirectory(id).appending(path: "project.json")
    }

    private func sessionsFile(_ id: ProjectID) -> URL {
        paths.projectDirectory(id).appending(path: "sessions.json")
    }

    private func write(_ value: some Encodable, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PercolatorJSON.encoder().encode(value).write(to: url, options: .atomic)
    }
}
