import PercolatorProtocol

/// Creating a project (#368).
extension DaemonStore {
    /// The daemon creates projects (277); New is hidden otherwise.
    public var supportsCreate: Bool { supports(method: "project.create") }

    /// Makes a project's folder in `parent` on the host and adds it (`project.create`), with a git repository unless `git` is
    /// off. Throws the daemon's reason, `gitIdentityMissing` among them; nothing stays behind then.
    public func createProject(name: String, parent: String, git: Bool, space: SpaceID? = nil) async throws -> Project {
        let params = ProjectCreateParams(name: name, parent: parent, git: git, space: space)
        guard case .project(let project) = try await send(.projectCreate(params)) else { throw ClientError.unexpectedResponse }
        // The answer may come before the event that has it.
        if !projects.contains(where: { $0.id == project.id }) { upsert(project) }
        return project
    }
}
