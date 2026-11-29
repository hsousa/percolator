import Foundation
import PercolatorProtocol

/// The Xcode a project's or session's agents and terminals launch with (ADR 0031, #1066). A change applies to new launches
/// only: nothing running restarts.
extension SessionManager {
    func setXcodeChoices(_ choices: XcodeChoices) { xcodeChoices = choices }

    /// `project.setXcode`: stores a version or build (nil clears); the same value is a no-op (no upsert).
    public func setProjectXcode(_ params: ProjectXcodeParams) async throws -> Project {
        let value = try XcodeChoices.validated(params.xcode)
        guard let current = await store.project(params.projectID), !removingProjects.contains(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        guard current.xcode != value else { return current }
        return try await store.updateProject(params.projectID) { $0.xcode = value }
    }

    /// `project.setUITestsScreen` (#1011): whether the project's UI tests may take this Mac's screen without a VM (nil
    /// clears); the same value is a no-op (no upsert).
    public func setProjectUITestsScreen(_ params: ProjectUITestsScreenParams) async throws -> Project {
        guard let current = await store.project(params.projectID), !removingProjects.contains(params.projectID) else {
            throw ProtocolError(code: .notFound, message: "No such project \(params.projectID)")
        }
        guard current.uiTestsScreen != params.allowed else { return current }
        return try await store.updateProject(params.projectID) { $0.uiTestsScreen = params.allowed }
    }

    /// `session.setXcode`: stores a version or build over the project's (nil clears); archived `invalidRequest`.
    public func setSessionXcode(_ params: SessionXcodeParams) async throws -> Session {
        let value = try XcodeChoices.validated(params.xcode)
        try await beginOperation(on: params.sessionID)
        defer { endOperation(on: params.sessionID) }
        guard let current = await store.session(params.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session \(params.sessionID)")
        }
        guard current.status != .archived else { throw ProtocolError(code: .invalidRequest, message: "\(current.name) is archived") }
        guard current.xcode != value else { return current }
        return try await store.updateSession(params.sessionID, durable: true) { $0.xcode = value }
    }

    /// The `DEVELOPER_DIR` `session`'s launches get (its or its project's Xcode, resolved); nil = none chosen or resolved.
    func developerDir(session: Session, project: Project) async -> String? {
        await xcodeChoices.adding(to: [:], session: session, project: project, notify: nil)["DEVELOPER_DIR"]
    }

    /// `xcode.list`: the installed Xcodes as xcslot reads them now.
    public func listXcodes() async throws -> XcodeList {
        try await xcodeChoices.list()
    }
}
