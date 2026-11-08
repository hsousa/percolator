import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostButtonModelTests {
    typealias F = HostScopeFixtures

    /// A link whose snapshot has the given sessions (statuses and unread), so a connected host has activity.
    final class SessionsLink: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let continuation: AsyncStream<SequencedEvent>.Continuation

        init(host: String, sessions: [(SessionStatus, Bool)]) {
            let hostID = HostID(rawValue: host)
            let project = Project(id: ProjectID(host: hostID, local: "p"), name: "p", path: "/", isGitRepository: false)
            let made = sessions.enumerated().map { index, entry in
                Session(
                    id: SessionID(host: hostID, local: "s\(index)"), projectID: project.id, name: "s\(index)",
                    workspace: .root, status: entry.0, agents: [],
                    createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), unread: entry.1
                )
            }
            welcome = Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: hostID,
                snapshot: Snapshot(projects: [project], sessions: made), seq: 0
            )
            (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func request(_ request: Request) async throws -> Response { .accepted }
        func close() async { continuation.finish() }
    }

    struct SessionsConnector: DaemonConnecting {
        let host: String
        let sessions: [(SessionStatus, Bool)]
        func connect() async throws -> any DaemonLink { SessionsLink(host: host, sessions: sessions) }
    }

    @Test func theButtonIsShownWithOneHostOrMoreAndHiddenWithNone() throws {
        #expect(!HostButtonModel.showsHostButton(hostCount: 0))
        #expect(HostButtonModel.showsHostButton(hostCount: 1))
        #expect(HostButtonModel.showsHostButton(hostCount: 2))
        #expect(HostButtonModel.showsHostButton(hostCount: 5))

        let hosts = F.hosts()
        #expect(HostButtonModel(hosts: hosts, selected: .local).isVisible)
        try hosts.addHost(name: "Studio", url: F.url("studio"))
        #expect(HostButtonModel(hosts: hosts, selected: .local).isVisible)
    }

    @Test func withThisMacAloneThePopoverListsOnlyThisMacCheckedAndNoBadge() {
        let model = HostButtonModel(hosts: F.hosts(), selected: .local)
        #expect(model.rows.map(\.name) == ["This Mac"])
        #expect(model.rows.map(\.isSelected) == [true])
        #expect(model.badge == HostActivity(waiting: 0, unread: 0))
        #expect(model.title == "This Mac")
    }

    @Test func rowsListThisMacFirstThenTheRemotes() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        try hosts.addHost(name: "Mini", url: F.url("mini"))
        let model = HostButtonModel(hosts: hosts, selected: studio.ref)
        #expect(model.rows.map(\.name) == ["This Mac", "Studio", "Mini"])
        #expect(model.rows.map(\.isSelected) == [false, true, false])
        #expect(model.title == "Studio")
    }

    @Test func aSelectedHostThatIsGoneReadsAsThisMac() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        try await hosts.removeHost(try #require(studio.remote?.id))
        let model = HostButtonModel(hosts: hosts, selected: studio.ref)
        #expect(model.title == "This Mac")
        #expect(model.rows.map(\.isSelected) == [true])

        // And the window that showed it falls back to This Mac (what the sidebar then shows).
        let scene = SceneModel()
        scene.selectHost(studio.ref)
        scene.reconcile(withHosts: Set(hosts.hosts.map(\.ref)))
        #expect(scene.selectedHost == .local)
    }

    @Test func theBadgeSumsOtherHostsAndExcludesTheSelectedOne() async throws {
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(
            local: SessionsConnector(host: "mac", sessions: [(.waiting, false), (.idle, true)]),
            registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))
        ) { host, _ in
            host.name == "Studio"
                ? SessionsConnector(host: "studio", sessions: [(.waiting, false), (.waiting, false), (.idle, true)])
                : SessionsConnector(host: "mini", sessions: [(.idle, true)])
        }
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let mini = try hosts.addHost(name: "Mini", url: F.url("mini"))
        hosts.startAll()
        defer { Task { await hosts.stopAll() } }
        #expect(await F.eventually { hosts.hosts.allSatisfy { $0.status == .connected } })

        let onLocal = HostButtonModel(hosts: hosts, selected: .local)
        #expect(onLocal.badge == HostActivity(waiting: 2, unread: 2))
        let onStudio = HostButtonModel(hosts: hosts, selected: studio.ref)
        #expect(onStudio.badge == HostActivity(waiting: 1, unread: 2))
        let onMini = HostButtonModel(hosts: hosts, selected: mini.ref)
        #expect(onMini.badge == HostActivity(waiting: 3, unread: 2))

        let studioRow = try #require(onLocal.rows.first { $0.ref == studio.ref })
        #expect(studioRow.waiting == 2 && studioRow.unread == 1)
        #expect(studioRow.dot == .connected && studioRow.caption == nil)
        #expect(onLocal.dot == .connected)
    }

    struct CaptionCase: Sendable, CustomTestStringConvertible {
        let state: HostStateModel
        let dot: StatusDot
        let caption: String?
        var testDescription: String { "\(state)" }
    }

    nonisolated static let captions: [CaptionCase] = [
        CaptionCase(state: .none, dot: .connected, caption: nil),
        CaptionCase(state: .hostIDConflict(name: "S"), dot: .attention, caption: "duplicate host id"),
        CaptionCase(state: .offline(attempt: 0, name: "S"), dot: .connecting, caption: "connecting…"),
        CaptionCase(state: .offline(attempt: 3, name: "S"), dot: .offline, caption: "offline"),
        CaptionCase(state: .awaitingApproval(code: "042137", name: "S"), dot: .attention, caption: "awaiting approval"),
        CaptionCase(state: .pairingDenied(name: "S"), dot: .attention, caption: "pairing denied"),
        CaptionCase(state: .pairingExpired(name: "S"), dot: .attention, caption: "pairing expired"),
        CaptionCase(state: .hostKeyChanged(name: "S"), dot: .attention, caption: "identity changed"),
        CaptionCase(state: .notAuthorized(name: "S"), dot: .attention, caption: "not authorized"),
        CaptionCase(state: .versionMismatch(name: "S"), dot: .attention, caption: "needs an update"),
        CaptionCase(state: .codeMismatch(name: "S"), dot: .attention, caption: "codes didn't match"),
    ]

    @Test(arguments: captions)
    func eachStateHasADotAndCaption(_ c: CaptionCase) {
        #expect(HostButtonModel.dot(for: c.state) == c.dot)
        #expect(HostButtonModel.caption(for: c.state) == c.caption)
    }

    @Test func aRemoteThatHasNotConnectedIsCaptionedConnecting() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let row = try #require(HostButtonModel(hosts: hosts, selected: .local).rows.first { $0.ref == studio.ref })
        #expect(row.dot == .connecting)
        #expect(row.caption == "connecting…")
        #expect(row.waiting == 0 && row.unread == 0)
    }
}
