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
    let hostID: HostID
    let daemonVersion: String

    init(manager: SessionManager, store: StateStore, agents: AgentSupervisor, hostID: HostID, daemonVersion: String) {
        self.manager = manager
        self.store = store
        self.agents = agents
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
            case .sessionCreate(let params):
                return .session(try await manager.createSession(params))
            case .sessionArchive(let params):
                return .session(try await manager.archiveSession(params))
            case .agentPrompt(let params):
                try await manager.prompt(params)
                return .accepted
            case .agentInterrupt(let target):
                try await agents.interrupt(target.agentID)
                return .accepted
            case .agentRespond(let params):
                try await agents.respond(to: params.requestID, from: params.agentID, with: params.decision)
                return .accepted
            case .agentSubscribe, .agentUnsubscribe:
                // Connection-scoped; DaemonServer handles these itself (Task 9).
                return .failure(ProtocolError(code: .invalidRequest, message: "\(request.method) is handled by the server"))
            case .terminalOpen, .terminalClose, .terminalResize, .terminalSubscribe, .terminalUnsubscribe:
                return .failure(ProtocolError(code: .internalError, message: "terminals are not available yet"))
            }
        } catch let error as ProtocolError {
            return .failure(error)
        } catch {
            return .failure(ProtocolError(code: .internalError, message: String(describing: error)))
        }
    }
}
