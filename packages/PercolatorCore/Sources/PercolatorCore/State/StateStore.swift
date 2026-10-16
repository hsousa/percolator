import Foundation
import PercolatorProtocol

/// Daemon-owned metadata for projects and sessions, persisted per project as JSON.
public actor StateStore {
    private let paths: PercolatorPaths
    private var projectsByID: [ProjectID: Project] = [:]
    private var sessionsByID: [SessionID: Session] = [:]

    public init(paths: PercolatorPaths) {
        self.paths = paths
    }

    public func load() throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: paths.projectsRoot.path) else { return }
        let decoder = PercolatorJSON.decoder()
        for directory in try fileManager.contentsOfDirectory(at: paths.projectsRoot, includingPropertiesForKeys: nil) {
            guard let projectData = try? Data(contentsOf: directory.appending(path: "project.json")) else { continue }
            let project = try decoder.decode(Project.self, from: projectData)
            projectsByID[project.id] = project
            if let sessionsData = try? Data(contentsOf: directory.appending(path: "sessions.json")) {
                for session in try decoder.decode([Session].self, from: sessionsData) {
                    sessionsByID[session.id] = session
                }
            }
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
        projectsByID[project.id] = project
        let directory = paths.projectDirectory(project.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try PercolatorJSON.encoder().encode(project).write(to: directory.appending(path: "project.json"), options: .atomic)
    }

    public func save(_ session: Session) throws {
        sessionsByID[session.id] = session
        let directory = paths.projectDirectory(session.projectID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try PercolatorJSON.encoder()
            .encode(sessions(in: session.projectID))
            .write(to: directory.appending(path: "sessions.json"), options: .atomic)
    }
}
