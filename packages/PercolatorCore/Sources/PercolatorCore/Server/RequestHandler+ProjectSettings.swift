import Foundation
import PercolatorProtocol

/// `project.settings` (#1382): an agent's `project_settings` tool, its own session's project only. Reads always; writes
/// only from an agent whose own permission mode isn't read-only (plan, dontAsk, read-only: `PersonOnly.rank` 0). The
/// person changes settings through `project.updateSetting`; every other caller is refused.
extension RequestHandler {
    static let readOnlyAgentWrite =
        "This agent's permission mode only reads, so it can't change the project's settings: ask the person, or switch modes first"

    static let readOnlyAgentTest =
        "This agent's permission mode only reads, so it can't run the project's setup: ask the person, or switch modes first"
    static let unansweredSetup = "Nothing is saved before the person answers: show them your suggestions and ask which to save first"

    /// A setup chat's `project.testSetup` (#1383) and `project.recordSetup` (#1731), judged before the allowlist; nil for any
    /// other request.
    func toolSetupChat(_ request: Request, scope: ToolScope) async -> Response? {
        let session: SessionID, refusal: String
        switch request {
        // It runs the project's commands.
        case .projectTestSetup(let target): (session, refusal) = (target.sessionID, Self.readOnlyAgentTest)
        case .projectRecordSetup(let params): (session, refusal) = (params.sessionID, Self.readOnlyAgentWrite)
        default: return nil
        }
        guard session == scope.sessionID else { return .failure(ToolScope.denied(request)) }
        if await agentOnlyReads(scope) { return .failure(ProtocolError(code: .permissionDenied, message: refusal)) }
        do {
            guard case .projectRecordSetup(let params) = request else {
                return .projectSetupTest(try await manager.testProjectSetup(session: session, agent: scope.agentID))
            }
            try await manager.recordSetup(params, agent: scope.agentID)
            return .accepted
        } catch let error as ProtocolError {
            return .failure(error)
        } catch {
            return .failure(ProtocolError(code: .internalError, message: String(describing: error)))
        }
    }

    /// A tool's `project.settings`, judged before the allowlist; nil for any other request.
    func toolProjectSettings(_ request: Request, scope: ToolScope) async -> Response? {
        guard case .projectSettings(let params) = request else { return nil }
        guard params.sessionID == scope.sessionID else { return .failure(ToolScope.denied(request)) }
        let changes = params.changes ?? [:]
        do {
            if !changes.isEmpty, changes[.permissionMode] == nil, await agentOnlyReads(scope) {
                return .failure(ProtocolError(code: .permissionDenied, message: Self.readOnlyAgentWrite))
            }
            if !changes.isEmpty, await manager.awaitsSetupAnswer(scope.agentID, in: params.sessionID) {
                return .failure(ProtocolError(code: .personRequired, message: Self.unansweredSetup))
            }
            let project = try await manager.agentProjectSettings(session: params.sessionID, changes: changes, shared: params.shared ?? false)
            return .project(Self.toolView(project))
        } catch let error as ProtocolError {
            return .failure(error)
        } catch {
            return .failure(ProtocolError(code: .internalError, message: String(describing: error)))
        }
    }

    /// The project as a tool sees it: id, name, folder, git or not, settings. Trust pins, accounts, the pool, Xcode, plan
    /// approval and the rest stay the person's (a tool's welcome holds no projects at all, `ToolScope.filter`).
    static func toolView(_ project: Project) -> Project {
        Project(id: project.id, name: project.name, path: project.path, isGitRepository: project.isGitRepository, settings: project.settings)
    }

    /// Whether the scope's agent runs in a mode that never edits (its resolved mode, project and global layers included).
    /// An agent no longer in the session reads only.
    func agentOnlyReads(_ scope: ToolScope) async -> Bool {
        guard let session = await store.session(scope.sessionID),
              let agent = session.agents.first(where: { $0.id == scope.agentID }),
              let project = await store.project(session.projectID) else { return true }
        let config = await manager.configs.config(for: project)
        let mode = await agents.resolvedSettings(for: agent, config: config).permissionMode
        return mode != nil && PersonOnly.rank(mode) == 0
    }
}

extension QuestionAnswer {
    /// Something was picked, typed or noted; a skipped question says nothing.
    var saysSomething: Bool {
        [answer, notes ?? ""].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
