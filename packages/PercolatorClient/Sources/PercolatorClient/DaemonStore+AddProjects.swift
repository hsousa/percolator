import PercolatorProtocol

/// What adding several projects came to: those added, in the order asked, and the folders refused with the reason.
public struct AddedProjects: Sendable {
    public struct Failure: Sendable {
        public var path: String
        public var error: any Error

        public init(path: String, error: any Error) {
            self.path = path
            self.error = error
        }
    }

    public var projects: [Project]
    public var failures: [Failure]

    public init(projects: [Project] = [], failures: [Failure] = []) {
        self.projects = projects
        self.failures = failures
    }
}

/// Adding several projects at once (#1727).
extension DaemonStore {
    /// The daemon lists the repositories in a folder (278); nothing is offered otherwise.
    public var supportsRepositories: Bool { supports(method: "host.repositories") }

    /// The repositories directly in the folder at `path` that could each be a project (`host.repositories`). `opened`: the
    /// folder the person opened, or `path` once they confirm. Throws `unsupported` before 278.
    public func repositories(in path: String, opened: String?) async throws -> HostRepositories {
        guard case .hostRepositories(let found) = try await send(.hostRepositories(HostRepositoriesParams(path: path, opened: opened))) else {
            throw ClientError.unexpectedResponse
        }
        return found
    }

    /// Adds the folders at `paths` to `space` one after another, so they are listed in that order; one that is refused stops
    /// none of the others.
    public func addProjects(paths: [String], space: SpaceID? = nil) async -> AddedProjects {
        var added = AddedProjects()
        for path in paths {
            do {
                added.projects.append(try await addProject(path: path, space: space))
            } catch {
                added.failures.append(AddedProjects.Failure(path: path, error: error))
            }
        }
        return added
    }
}
