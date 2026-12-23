import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct SessionAccountMenuTests {
    static let host = HostID(rawValue: "h")

    static func session(started: Bool, accountID: AccountID? = nil) -> Session {
        let agent = Agent(id: AgentID(host: host, local: "a"), conversationID: started ? "conv" : nil, previousConversationIDs: [], accountID: accountID)
        return Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main",
            workspace: .root, status: .idle, agents: [agent],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test func aStartedSessionAsksBeforeMovingToAnotherAccount() {
        #expect(SessionAccountMenu.needsConfirmation(agent: Self.session(started: true, accountID: "work").agents[0], target: "home"))
        #expect(SessionAccountMenu.needsConfirmation(agent: Self.session(started: true, accountID: "work").agents[0], target: nil))
        #expect(SessionAccountMenu.needsConfirmation(agent: Self.session(started: true).agents[0], target: "work"))
    }

    @Test func choosingTheSameAccountNeverAsks() {
        #expect(!SessionAccountMenu.needsConfirmation(agent: Self.session(started: true, accountID: "work").agents[0], target: "work"))
        // No pin and System's id are the same choice.
        #expect(!SessionAccountMenu.needsConfirmation(agent: Self.session(started: true).agents[0], target: nil))
        #expect(!SessionAccountMenu.needsConfirmation(agent: Self.session(started: true).agents[0], target: Account.defaultID))
        #expect(!SessionAccountMenu.needsConfirmation(agent: Self.session(started: true, accountID: Account.defaultID).agents[0], target: nil))
    }

    @Test func aSessionWithNoConversationSwitchesAtOnce() {
        #expect(!SessionAccountMenu.needsConfirmation(agent: Self.session(started: false, accountID: "work").agents[0], target: "home"))
        #expect(!SessionAccountMenu.needsConfirmation(agent: Self.session(started: false).agents[0], target: "work"))
    }

    /// A daemon whose snapshot holds `session`; records each `session.setAccount` and answers with the session.
    private final class AccountLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events = AsyncStream<SequencedEvent>.makeStream().stream
        private let sent = Mutex<[SetAccountParams]>([])
        var setAccounts: [SetAccountParams] { sent.withLock { $0 } }
        private let session: Session

        init(session: Session) {
            self.session = session
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: session.id.host,
                snapshot: Snapshot(projects: [], sessions: [session]), seq: 0
            )
        }

        func request(_ request: Request) async throws -> Response {
            guard case .sessionSetAccount(let params) = request else { return .accepted }
            sent.withLock { $0.append(params) }
            return .session(session)
        }

        func close() async {}
    }

    private final class SingleLinkConnector: DaemonConnecting, Sendable {
        let link: any DaemonLink
        init(_ link: any DaemonLink) { self.link = link }
        func connect() async throws -> any DaemonLink { link }
    }

    private static func connectedStore(_ link: AccountLink) async -> DaemonStore {
        let store = DaemonStore(connector: SingleLinkConnector(link))
        store.start()
        _ = await HostScopeFixtures.eventually { if case .connected = store.connection { true } else { false } }
        return store
    }

    @Test func aStartedSessionWaitsForTheConfirmationThenRestarts() async throws {
        let session = Self.session(started: true, accountID: "work")
        let link = AccountLink(session: session)
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        // Judged on the store's session, not the caller's (a stale copy with no conversation would skip the question).
        SessionAccountMenu.setAccount(nil, for: session.agents[0].id, in: session.id, store: store, scene: scene)
        #expect(scene.confirmingAccountSwitch == SceneModel.AccountSwitch(sessionID: session.id, agentID: session.agents[0].id, accountID: nil, accountName: "System"))
        let pending = try #require(scene.confirmingAccountSwitch)
        SessionAccountMenu.confirmSwitch(pending, store: store, scene: scene)
        #expect(await HostScopeFixtures.eventually { link.setAccounts.count == 1 })
        // Exactly one: the question itself sent nothing.
        #expect(link.setAccounts.count == 1)
        #expect(link.setAccounts.first?.restart == true)
        #expect(link.setAccounts.first?.agentID == session.agents[0].id)
        #expect(link.setAccounts.first?.accountID == nil)
        await store.stop()
    }

    /// Re-choosing a started session's own account (the picker is enabled) sends nothing and asks nothing: the daemon
    /// would have nothing to change.
    @Test(arguments: [("work", "work"), (nil, nil), (nil, Account.defaultID)] as [(AccountID?, AccountID?)])
    func choosingTheSessionsOwnAccountSendsNothing(_ pin: AccountID?, _ target: AccountID?) async throws {
        let session = Self.session(started: true, accountID: pin)
        let link = AccountLink(session: session)
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        SessionAccountMenu.setAccount(target, for: session.agents[0].id, in: session.id, store: store, scene: scene)
        #expect(scene.confirmingAccountSwitch == nil)

        // A later confirmed switch is the only request: had the same-account choice sent one, it would be queued first.
        SessionAccountMenu.confirmSwitch(
            SceneModel.AccountSwitch(sessionID: session.id, agentID: session.agents[0].id, accountID: "home", accountName: "Home"), store: store, scene: scene
        )
        #expect(await HostScopeFixtures.eventually { link.setAccounts.count == 1 })
        #expect(link.setAccounts.map(\.accountID) == ["home"])
        await store.stop()
    }

    @Test func aSessionWithNoConversationIsPinnedWithoutAsking() async {
        let session = Self.session(started: false)
        let link = AccountLink(session: session)
        let store = await Self.connectedStore(link)
        let scene = SceneModel()
        SessionAccountMenu.setAccount("work", for: session.agents[0].id, in: session.id, store: store, scene: scene)
        #expect(scene.confirmingAccountSwitch == nil)
        #expect(await HostScopeFixtures.eventually { link.setAccounts.count == 1 })
        #expect(link.setAccounts.first?.accountID == "work")
        #expect(link.setAccounts.first?.restart == nil)
        await store.stop()
    }
}
