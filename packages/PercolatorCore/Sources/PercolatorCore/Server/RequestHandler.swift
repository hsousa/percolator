import Foundation
import PercolatorProtocol

/// Maps one request to one response without throwing. `DaemonServer` depends on this, not the concrete handler.
public protocol RequestHandling: Sendable {
    func handle(_ request: Request) async -> Response
}

/// The daemon's `RequestHandling`: routes each request to `SessionManager` / `StateStore`.
public struct RequestHandler: RequestHandling {
    let manager: SessionManager
    let store: StateStore
    let agents: AgentSupervisor
    let terminals: TerminalSupervisor
    let diffs: (any DiffSubscribing)?
    let accounts: AccountService?
    let hostID: HostID
    let daemonVersion: String

    init(manager: SessionManager, store: StateStore, agents: AgentSupervisor, terminals: TerminalSupervisor, diffs: (any DiffSubscribing)? = nil, accounts: AccountService? = nil, hostID: HostID, daemonVersion: String) {
        self.manager = manager
        self.store = store
        self.agents = agents
        self.terminals = terminals
        self.diffs = diffs
        self.accounts = accounts
        self.hostID = hostID
        self.daemonVersion = daemonVersion
    }

    public func handle(_ request: Request) async -> Response {
        do {
            switch request {
            case .hello(let hello):
                guard hello.protocolVersion == ProtocolVersion.current else {
                    return .failure(ProtocolError(
                        code: .versionMismatch,
                        message: "Daemon speaks protocol \(ProtocolVersion.current), client sent \(hello.protocolVersion)"
                    ))
                }
                let state = await store.welcomeState()
                return .welcome(Welcome(
                    protocolVersion: ProtocolVersion.current,
                    daemonVersion: daemonVersion,
                    hostID: hostID,
                    snapshot: state.snapshot,
                    seq: state.seq
                ))
            case .projectAdd(let params):
                return .project(try await manager.addProject(path: params.path))
            case .projectTrust(let target):
                return .projectTrust(try await manager.projectTrust(target))
            case .projectSetTrust(let params):
                return .project(try await manager.setProjectTrust(params))
            case .sessionCreate(let params):
                return .session(try await manager.createSession(params))
            case .sessionArchive(let params):
                return .session(try await manager.archiveSession(params))
            case .layoutApply(let params):
                return .session(try await manager.applyLayout(params))
            case .agentPrompt(let params):
                try await manager.prompt(params)
                return .accepted
            case .agentInterrupt(let target):
                try await agents.interrupt(target.agentID)
                return .accepted
            case .agentRespond(let params):
                try await agents.respond(to: params.requestID, from: params.agentID, with: params.decision)
                return .accepted
            case .agentHistory(let params):
                return .history(try await agents.history(params.agentID, before: params.before, limit: params.limit))
            case .agentSubscribe, .agentUnsubscribe:
                // Connection-scoped; DaemonServer handles these itself (Task 9).
                return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) is handled by the server"))
            case .terminalOpen(let params):
                return .terminal(try await manager.openTerminal(params))
            case .terminalRestart(let params):
                return .terminal(try await manager.restartTerminal(params))
            case .terminalClose(let target):
                try await manager.closeTerminal(target.terminalID)
                return .accepted
            case .terminalResize(let params):
                try await terminals.resize(params.terminalID, cols: params.cols, rows: params.rows)
                return .accepted
            case .terminalSubscribe, .terminalUnsubscribe:
                // Connection-scoped; DaemonServer handles these itself.
                return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) is handled by the server"))
            case .diffSubscribe, .diffUnsubscribe:
                // Connection-scoped; DaemonServer handles these itself.
                return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) is handled by the server"))
            case .sessionMarkSeen(let target):
                return .session(try await manager.markSeen(target))
            case .diffFile(let params):
                guard let diffs else { return .failure(ProtocolError(code: .invalidRequest, message: "Diffs aren't available")) }
                return .diffFile(try await diffs.file(params.sessionID, path: params.path))
            case .agentOpenInTerminal(let params):
                return .terminal(try await manager.openAgentInTerminal(params))
            case .agentReturnToRendered(let target):
                return .session(try await manager.returnAgentToRendered(target))
            case .projectSetTint(let params):
                return .project(try await manager.setProjectTint(params))
            case .sessionSetAccount(let params):
                return .session(try await manager.setSessionAccount(params))
            case .projectSetDefaultAccount(let params):
                return .project(try await manager.setProjectDefaultAccount(params))
            case .accountList, .accountCreate, .accountRename, .accountRemove, .accountRefresh, .accountLoginTerminal:
                guard let accounts else { return .failure(ProtocolError(code: .invalidRequest, message: "Accounts aren't available")) }
                return try await handle(request, accounts: accounts)
            }
        } catch let error as ProtocolError {
            return .failure(error)
        } catch {
            return .failure(ProtocolError(code: .internalError, message: String(describing: error)))
        }
    }

    private func handle(_ request: Request, accounts: AccountService) async throws -> Response {
        switch request {
        case .accountList:
            return .accounts(await accounts.list())
        case .accountCreate(let params):
            return .account(try await accounts.create(label: params.label))
        case .accountRename(let params):
            return .account(try await accounts.rename(params.accountID, label: params.label))
        case .accountRemove(let params):
            try await accounts.remove(params.accountID, force: params.force)
            return .accepted
        case .accountRefresh(let target):
            return .account(try await accounts.refresh(target.accountID))
        case .accountLoginTerminal(let target):
            // 80x24 until the client attaches and resizes, as for a restored terminal.
            return .terminal(try await accounts.loginTerminal(target.accountID, cols: 80, rows: 24))
        default:
            return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) isn't an account request"))
        }
    }
}
