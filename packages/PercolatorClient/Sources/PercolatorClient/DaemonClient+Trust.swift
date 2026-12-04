import PercolatorProtocol

/// Project trust requests (split out of `DaemonClient.swift` to keep it under SwiftLint's length limits).
extension DaemonClient {
    /// What the project's repo commits that needs approval before it runs, and where approval stands. Evaluated fresh
    /// each call; the daemon ignores those commands until `setProjectTrust` approves exactly the `hash` shown.
    /// `session`: judged on that session's workspace (#1271); an older daemon answers for the project root.
    public func projectTrust(_ id: ProjectID, session: SessionID? = nil) async throws -> ProjectTrustStatus {
        switch try await request(.projectTrust(ProjectTrustTarget(projectID: id, sessionID: session))) {
        case .projectTrust(let status): return status
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// Approves the commands that hash to `hash` (from `projectTrust`), or revokes approval with nil. Refused if the
    /// repo's commands no longer hash to `hash`.
    @discardableResult
    public func setProjectTrust(_ id: ProjectID, hash: String?, session: SessionID? = nil) async throws -> Project {
        switch try await request(.projectSetTrust(SetTrustParams(projectID: id, hash: hash, sessionID: session))) {
        case .project(let project): return project
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// One Claude project file a trust review lists (`TrustItem.isClaudeFile`), now and as last approved (#744).
    public func projectTrustFile(_ id: ProjectID, file: String, session: SessionID? = nil) async throws -> TrustFile {
        switch try await request(.projectTrustFile(TrustFileParams(projectID: id, file: file, sessionID: session))) {
        case .trustFile(let file): return file
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }
}
