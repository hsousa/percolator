import Foundation
import PercolatorProtocol

/// The Xcode a project or session launches with (ADR 0031, #1067). Plain requests: the choices arrive with
/// `project.upserted`/`session.upserted`; the installed list is only the answer's (never mirrored).
extension DaemonStore {
    /// The host's installed Xcodes, newest first.
    public func listXcodes() async throws -> [XcodeInstall] {
        guard case .xcodes(let list) = try await send(.xcodeList) else { throw ClientError.unexpectedResponse }
        return list.xcodes
    }

    /// A version or build; nil = none chosen (the default Xcode).
    public func setProjectXcode(_ projectID: ProjectID, xcode: String?) async throws {
        guard case .project = try await send(.projectSetXcode(ProjectXcodeParams(projectID: projectID, xcode: xcode)))
        else { throw ClientError.unexpectedResponse }
    }

    /// A version or build over the project's; nil = the project's applies.
    public func setSessionXcode(_ sessionID: SessionID, xcode: String?) async throws {
        guard case .session = try await send(.sessionSetXcode(SessionXcodeParams(sessionID: sessionID, xcode: xcode)))
        else { throw ClientError.unexpectedResponse }
    }
}

/// The project's UI-tests-on-this-screen choice (#1011). Plain request: the choice arrives with `project.upserted`.
extension DaemonStore {
    /// true = may use this Mac's screen without a VM, false = never, nil = the default (agents: VM only).
    public func setProjectUITestsScreen(_ projectID: ProjectID, allowed: Bool?) async throws {
        guard case .project = try await send(.projectSetUITestsScreen(ProjectUITestsScreenParams(projectID: projectID, allowed: allowed)))
        else { throw ClientError.unexpectedResponse }
    }
}
