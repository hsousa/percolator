import Foundation
import PercolatorProtocol

/// `history.search` / `history.read` (#870, #1150, ADR 0037): the person reads everything; a tool reads what
/// `agent.historyAccess` (global config) allows, never another host's ids. Every answer names its sessions and projects.
extension RequestHandler {
    static let historyAccessOff = "Agents can't read this Mac's history: agent.historyAccess is off"

    /// A tool's history request, judged against `agent.historyAccess`; nil for any other request.
    func toolHistory(_ request: Request, scope: ToolScope) async -> Response? {
        let ask: HistoryAsk
        let hosts: [HostID]
        switch request {
        case .historySearch(let params):
            ask = .search(params)
            hosts = [params.projectID?.host, params.sessionID?.host, params.agentID?.host].compactMap(\.self)
        case .historyRead(let params):
            ask = .read(params)
            hosts = [params.sessionID?.host, params.agentID?.host].compactMap(\.self)
        default:
            return nil
        }
        let denied = Response.failure(ToolScope.denied(request))
        guard hosts.allSatisfy({ $0 == hostID }), let caller = await store.session(scope.sessionID),
              await store.project(caller.projectID) != nil else { return denied }
        // A global-only key: the global layer alone, no repo files read or trusted.
        let loader = manager.configs.loader
        let access = await BlockingIO.runToCompletion { loader.load(repositoryRoot: nil).config.historyAccess }
        guard access != .off else { return .failure(ProtocolError(code: .permissionDenied, message: Self.historyAccessOff)) }
        // `project` access: every id given, and a read's conversation, must be the caller's project's.
        let own = access == .project ? caller.projectID : nil
        do {
            switch ask {
            case .search(var params):
                if let own {
                    guard await inProject(own, project: params.projectID, session: params.sessionID, agent: params.agentID) else { return denied }
                    if params.projectID == nil, params.sessionID == nil, params.agentID == nil { params.projectID = own }
                }
                return .historySearch(await named(try await agents.searchHistory(params)))
            case .read(let params):
                if let own, await !inProject(own, project: nil, session: params.sessionID, agent: params.agentID) { return denied }
                let answer: HistoryReadAnswer
                do {
                    answer = try await agents.readHistory(params)
                } catch let error as ProtocolError where own != nil && error.code == .notFound {
                    // Reads alike whether another project's conversation exists or none does.
                    return denied
                }
                // A conversation id alone names no project: its owner's is checked once found.
                if let own, answer.projectID != own.description { return denied }
                return .historyRead(await named(answer.page))
            }
        } catch let error as ProtocolError {
            return .failure(error)
        } catch {
            return .failure(ProtocolError(code: .internalError, message: String(describing: error)))
        }
    }

    private enum HistoryAsk {
        case search(HistorySearchParams)
        case read(HistoryReadParams)
    }

    /// Whether every id given belongs to `own` (an unknown session or agent doesn't).
    private func inProject(_ own: ProjectID, project: ProjectID?, session: SessionID?, agent: AgentID?) async -> Bool {
        if let project, project != own { return false }
        if let session, await store.session(session)?.projectID != own { return false }
        if let agent, await store.session(containingAgent: agent)?.projectID != own { return false }
        return true
    }

    /// The hits with their session's name, project's name and archived flag (absent for a session that's gone).
    func named(_ results: HistorySearchResults) async -> HistorySearchResults {
        var results = results
        var names: [SessionID: Naming] = [:]
        for index in results.hits.indices {
            let sessionID = results.hits[index].sessionID
            let naming: Naming
            if let known = names[sessionID] {
                naming = known
            } else {
                naming = await self.naming(sessionID)
                names[sessionID] = naming
            }
            results.hits[index].sessionName = naming.session
            results.hits[index].projectName = naming.project
            results.hits[index].archived = naming.archived
        }
        return results
    }

    func named(_ page: HistoryReadPage) async -> HistoryReadPage {
        var page = page
        let naming = await naming(page.sessionID)
        page.sessionName = naming.session
        page.projectName = naming.project
        page.archived = naming.archived
        return page
    }

    private struct Naming {
        var session: String?
        var project: String?
        var archived: Bool?
    }

    private func naming(_ sessionID: SessionID) async -> Naming {
        guard let session = await store.session(sessionID) else { return Naming() }
        let project = await store.project(session.projectID)
        return Naming(session: session.name, project: project?.name, archived: session.status == .archived)
    }
}
