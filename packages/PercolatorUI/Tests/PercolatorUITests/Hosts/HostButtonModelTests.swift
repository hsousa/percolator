import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostButtonModelTests {
    typealias F = HostFixtures

    private func model(_ hosts: HostsStore, selected: HostRef) throws -> HostButtonModel {
        try #require(HostButtonModel(hosts: hosts, selected: selected))
    }

    @Test func thereIsAButtonOnceThereIsAHostAndNoneWithout() throws {
        #expect(HostButtonModel(hosts: F.remoteOnlyHosts(), selected: .local) == nil)
        #expect(HostButtonModel(hosts: F.hosts(), selected: .local) != nil)
        let remoteOnly = F.remoteOnlyHosts()
        try remoteOnly.addHost(name: "Studio", url: F.url("studio"))
        #expect(HostButtonModel(hosts: remoteOnly, selected: .local) != nil)
    }

    @Test func withThisMacAloneThePopoverListsOnlyThisMacCheckedAndNoBadge() throws {
        let model = try model(F.hosts(), selected: .local)
        #expect(model.rows.map(\.name) == ["This Mac"])
        #expect(model.rows.map(\.isSelected) == [true])
        #expect(model.badge == HostActivity(waiting: 0, unread: 0))
        #expect(model.badgeCount == 0)
        #expect(model.title == "This Mac")
        #expect(model.shown == .local)
    }

    @Test func rowsListThisMacFirstThenTheRemotes() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        try hosts.addHost(name: "Mini", url: F.url("mini"))
        let model = try model(hosts, selected: studio.ref)
        #expect(model.rows.map(\.name) == ["This Mac", "Studio", "Mini"])
        #expect(model.rows.map(\.isSelected) == [false, true, false])
        #expect(model.title == "Studio")
    }

    @Test func aSelectedHostThatIsGoneReadsAsThisMac() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        try await hosts.removeHost(try #require(studio.remote?.id))
        let model = try model(hosts, selected: studio.ref)
        #expect(model.title == "This Mac")
        #expect(model.rows.map(\.isSelected) == [true])
    }

    /// iOS (#434): no This Mac, so a selection that isn't a known host (none yet, or a removed one) shows the first host.
    @Test func withoutALocalDaemonAnUnknownSelectionShowsTheFirstHost() async throws {
        let hosts = F.remoteOnlyHosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let mini = try hosts.addHost(name: "Mini", url: F.url("mini"))
        #expect(try model(hosts, selected: .local).shown == studio.ref)
        #expect(try model(hosts, selected: mini.ref).shown == mini.ref)
        try await hosts.removeHost(try #require(studio.remote?.id))
        let fallback = try model(hosts, selected: studio.ref)
        #expect(fallback.shown == mini.ref)
        #expect(fallback.rows.map(\.isSelected) == [true])
    }

    /// The one shown-host rule the button and the iOS list both use.
    @Test func theShownHostIsTheSelectionElseThisMacElseTheFirst() throws {
        let withMac = F.hosts()
        let studio = try withMac.addHost(name: "Studio", url: F.url("studio"))
        #expect(HostButtonModel.shownHost(in: withMac, selected: studio.ref)?.ref == studio.ref)
        #expect(HostButtonModel.shownHost(in: withMac, selected: .remote("gone"))?.ref == .local)
        let remoteOnly = F.remoteOnlyHosts()
        #expect(HostButtonModel.shownHost(in: remoteOnly, selected: .local) == nil)
        let mini = try remoteOnly.addHost(name: "Mini", url: F.url("mini"))
        #expect(HostButtonModel.shownHost(in: remoteOnly, selected: .remote("gone"))?.ref == mini.ref)
    }

    @Test func theBadgeSumsOtherHostsAndExcludesTheSelectedOne() async throws {
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(
            local: F.SessionsConnector(host: "mac", sessions: [(.waiting, false), (.idle, true)]),
            registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))
        ) { host, _ in
            host.name == "Studio"
                ? F.SessionsConnector(host: "studio", sessions: [(.waiting, false), (.waiting, false), (.idle, true)])
                : F.SessionsConnector(host: "mini", sessions: [(.idle, true)])
        }
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let mini = try hosts.addHost(name: "Mini", url: F.url("mini"))
        hosts.startAll()
        defer { Task { await hosts.stopAll() } }
        #expect(await F.eventually { hosts.hosts.allSatisfy { $0.status == .connected } })

        let onLocal = try model(hosts, selected: .local)
        #expect(onLocal.badge == HostActivity(waiting: 2, unread: 2))
        #expect(onLocal.badgeCount == 4)
        let onStudio = try model(hosts, selected: studio.ref)
        #expect(onStudio.badge == HostActivity(waiting: 1, unread: 2))
        #expect(onStudio.badgeCount == 3)
        let onMini = try model(hosts, selected: mini.ref)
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
        CaptionCase(state: .appOutdated(name: "S"), dot: .attention, caption: "update this app"),
        CaptionCase(state: .codeMismatch(name: "S"), dot: .attention, caption: "codes didn't match"),
    ]

    @Test(arguments: captions)
    func eachStateHasADotAndCaption(_ c: CaptionCase) {
        #expect(HostButtonModel.dot(for: c.state) == c.dot)
        #expect(HostButtonModel.caption(for: c.state) == c.caption)
    }

    /// Each dot has its own colour (shape is the same: the label and caption carry the meaning too).
    @Test func eachDotHasItsOwnColour() {
        let dots: [StatusDot] = [.connected, .connecting, .offline, .attention]
        #expect(Set(dots.map { "\($0.color)" }).count == dots.count)
        #expect(Set(dots.map(\.label)).count == dots.count)
    }

    @Test func rowsAreIdentifiedByHost() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        #expect(try model(hosts, selected: .local).rows.map(\.id) == [.local, studio.ref])
    }

    @Test func aRemoteThatHasNotConnectedIsCaptionedConnecting() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let row = try #require(try model(hosts, selected: .local).rows.first { $0.ref == studio.ref })
        #expect(row.dot == .connecting)
        #expect(row.caption == "connecting…")
        #expect(row.waiting == 0 && row.unread == 0)
    }
}
