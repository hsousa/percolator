import Foundation
import PercolatorProtocol
import Synchronization
@testable import PercolatorClient

/// Hands out queued links (or failures) one per `connect`; with nothing queued it waits for the next `enqueue`
/// (or until cancelled), so a test can script a host whose id it learns only after the connection started.
final class WaitingConnector: DaemonConnecting, Sendable {
    private struct State {
        var queue: [Result<ScriptedLink, any Error>] = []
        var waiter: (id: UUID, continuation: CheckedContinuation<Result<ScriptedLink, any Error>, Never>)?
        var attempts = 0
    }
    private let state = Mutex(State())

    var attempts: Int { state.withLock { $0.attempts } }
    func enqueue(_ link: ScriptedLink) { deliver(.success(link)) }
    func enqueue(failure error: any Error) { deliver(.failure(error)) }

    private func deliver(_ item: Result<ScriptedLink, any Error>) {
        let waiter = state.withLock { state -> CheckedContinuation<Result<ScriptedLink, any Error>, Never>? in
            guard let waiter = state.waiter else {
                state.queue.append(item)
                return nil
            }
            state.waiter = nil
            return waiter.continuation
        }
        waiter?.resume(returning: item)
    }

    func connect() async throws -> any DaemonLink {
        let id = UUID()
        let next = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let ready = state.withLock { state -> Result<ScriptedLink, any Error>? in
                    state.attempts += 1
                    if !state.queue.isEmpty { return state.queue.removeFirst() }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    state.waiter = (id, continuation)
                    return nil
                }
                if let ready { continuation.resume(returning: ready) }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Result<ScriptedLink, any Error>, Never>? in
                guard let waiter = state.waiter, waiter.id == id else { return nil }
                state.waiter = nil
                return waiter.continuation
            }
            waiter?.resume(returning: .failure(CancellationError()))
        }
        return try next.get()
    }
}

/// The connectors a `HostsStore` made, by host id, with the status callback each was given.
@MainActor final class ConnectorBox {
    private(set) var connectors: [String: WaitingConnector] = [:]
    private(set) var statusSinks: [String: @Sendable (RemoteHostStatus) -> Void] = [:]
    private(set) var made: [String: Int] = [:]
    private(set) var urls: [String: URL] = [:]
    /// Each connector's invitation, in the order they were made (nil: none).
    private(set) var invitations: [String: [PairingInvitationBox?]] = [:]
    /// Each connector's registry entry as handed to the factory, in the order they were made.
    private(set) var hosts: [String: [RemoteHost]] = [:]

    /// The connector the next connection to `id` gets (made now if needed, so links can be queued before the store exists).
    func connector(_ id: String) -> WaitingConnector {
        if let existing = connectors[id] { return existing }
        let connector = WaitingConnector()
        connectors[id] = connector
        return connector
    }

    /// Makes the next connector for `id` a fresh one (a host whose URL changed gets a new connector).
    func renew(_ id: String) { connectors[id] = nil }

    func report(_ status: RemoteHostStatus, for id: String) { statusSinks[id]?(status) }

    var factory: HostsStore.ConnectorFactory {
        { [self] host, status in
            made[host.id, default: 0] += 1
            statusSinks[host.id] = status
            urls[host.id] = host.url
            return connector(host.id)
        }
    }

    /// Like `factory`, keeping the invitation each connector was given.
    var invitingFactory: HostsStore.InvitingConnectorFactory {
        { [self] host, invitation, status in
            invitations[host.id, default: []].append(invitation)
            hosts[host.id, default: []].append(host)
            return factory(host, status)
        }
    }
}

/// A secret store whose deletes fail (a Keychain error), to check a removal still tears the connection down.
final class FailingDeleteSecretStore: SecretStore {
    struct Failure: Error, Equatable {}
    let inner = InMemorySecretStore()

    func get(_ account: String) throws -> Data? { try inner.get(account) }
    func set(_ data: Data, for account: String) throws { try inner.set(data, for: account) }
    func setIfAbsent(_ data: Data, for account: String) throws -> Bool { try inner.setIfAbsent(data, for: account) }
    func delete(_ account: String) throws { throw Failure() }
}

enum HostFixtures {
    static let keyA = Data(repeating: 7, count: 32).base64EncodedString()
    static let keyB = Data(repeating: 9, count: 32).base64EncodedString()

    static func directory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "percolator-hostsstore-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    static func url(_ name: String) -> URL { URL(string: "wss://\(name).example.com/percolator")! }

    /// A welcome from a daemon with its own host id (`hostID` qualifies its sessions).
    static func welcome(host: String, sessions: [Session] = [], seq: UInt64 = 0) -> Welcome {
        let project = project(host: host)
        return Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test-\(host)", hostID: HostID(rawValue: host),
            snapshot: Snapshot(projects: [project], sessions: sessions, accounts: []), seq: seq, epoch: nil
        )
    }

    static func project(host: String) -> Project {
        Project(id: ProjectID(host: HostID(rawValue: host), local: "p"), name: "demo-\(host)", path: "/tmp/\(host)", isGitRepository: true)
    }

    static func session(_ name: String, host: String, status: SessionStatus = .idle, unread: Bool = false, limit: AgentLimit? = nil) -> Session {
        let hostID = HostID(rawValue: host)
        var session = Session(
            id: SessionID(host: hostID, local: "s-\(name)"), projectID: project(host: host).id, name: name, workspace: .root, status: status,
            agents: [Agent(id: AgentID(host: hostID, local: "a-\(name)"), conversationID: nil, previousConversationIDs: [])],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        session.agents[0].limit = limit
        session.agents[0].unread = unread
        return session
    }
}
