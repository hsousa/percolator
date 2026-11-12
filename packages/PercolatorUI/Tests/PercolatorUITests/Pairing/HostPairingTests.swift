import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

/// `HostPairing` (#433): adding a host from an invitation link and following it, as the iOS pairing sheet does (the
/// Mac's Add Host drives the same type: `AddHostLinkTests`, `AddHostModelTests` in the Mac app).
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostPairingTests {
    typealias F = HostFixtures

    static let key = Data([0x3f, 0x9a, 0x71, 0xc0] + Array(repeating: 0x55, count: 26) + [0xd2, 0xe1])
    static let token = Data(repeating: 0x07, count: InvitationProofs.tokenLength)

    static func link(token: Data = token, urls: [String] = ["ws://studio.local:7420", "ws://100.64.0.2:7420"]) -> PairingLink {
        PairingLink(scheme: PairingLink.debugScheme, hostKey: key, token: token, expiresAt: .distantFuture, hostName: "Studio", urls: urls)
    }

    /// How the fake host answers every connect (changeable mid-test).
    final class FakeHost: Sendable {
        enum Answer: Sendable { case connect, unreachable, fail(any PermanentConnectError) }
        private let state = Mutex<(answer: Answer, invitations: Int, box: PairingInvitationBox?)>((.connect, 0, nil))

        init(_ answer: Answer = .connect) { state.withLock { $0.answer = answer } }

        var answer: Answer {
            get { state.withLock { $0.answer } }
            set { state.withLock { $0.answer = newValue } }
        }

        var invitations: Int { state.withLock { $0.invitations } }
        var lastInvitation: PairingInvitationBox? { state.withLock { $0.box } }

        func invited(_ box: PairingInvitationBox) {
            state.withLock {
                $0.invitations += 1
                $0.box = box
            }
        }
    }

    struct HostConnector: DaemonConnecting {
        let host: FakeHost
        func connect() async throws -> any DaemonLink {
            switch host.answer {
            case .connect: return F.StaticLink(host: "studio")
            case .unreachable: throw ClientError.connectionClosed
            case .fail(let error): throw error
            }
        }
    }

    static func hosts(_ host: FakeHost) -> HostsStore {
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        return HostsStore(
            local: nil, registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))
        ) { (_: RemoteHost, invitation: PairingInvitationBox?, _: @escaping @Sendable (RemoteHostStatus) -> Void) -> any DaemonConnecting in
            if let invitation { host.invited(invitation) }
            return HostConnector(host: host)
        }
    }

    static func paired(_ hosts: HostsStore) async throws -> HostConnection {
        let first = try hosts.addHost(link: link(token: Data(repeating: 0x01, count: InvitationProofs.tokenLength)), name: "Studio")
        #expect(await F.eventually { first.status == .connected })
        return first
    }

    @Test func aLinkConnectsWithoutACode() async throws {
        let host = FakeHost()
        let hosts = Self.hosts(host)
        let pairing = HostPairing(device: "iPhone")
        #expect(!pairing.isUnderway)
        let added = try pairing.add(link: Self.link(), name: "Studio", hosts: hosts)
        #expect(pairing.phase == .connecting)
        #expect(pairing.isUnderway)
        #expect(pairing.fromLink)
        #expect(pairing.addedHost == added.ref)
        #expect(pairing.targetRoutes.count == 2)
        #expect(host.invitations == 1)
        #expect(await F.eventually { pairing.phase == .connected })
        #expect(pairing.connectedHost == added.ref)
        #expect(pairing.addedHost == nil)
        await hosts.stopAll()
    }

    @Test func anUnreachableHostWaitsForTryAgain() async throws {
        let host = FakeHost(.unreachable)
        let hosts = Self.hosts(host)
        let pairing = HostPairing(device: "iPhone")
        let added = try pairing.add(link: Self.link(), name: "Studio", hosts: hosts)
        let expected = HostPairing.Message.unreachable(name: "Studio", routes: "studio.local:7420 and 100.64.0.2:7420")
        #expect(await F.eventually { pairing.phase == .unreachable(expected) })
        #expect(hosts.remotes.map(\.ref) == [added.ref])
        host.answer = .connect
        await pairing.retry(hosts: hosts)
        #expect(await F.eventually { pairing.phase == .connected })
        await hosts.stopAll()
    }

    @Test func retryIsOnlyForAnUnreachableHost() async {
        let hosts = Self.hosts(FakeHost())
        let pairing = HostPairing(device: "iPhone")
        await pairing.retry(hosts: hosts)
        #expect(pairing.phase == .idle)
    }

    @Test func cancellingRemovesTheAddedHost() async throws {
        let hosts = Self.hosts(FakeHost(.unreachable))
        let pairing = HostPairing(device: "iPhone")
        try pairing.add(link: Self.link(), name: "Studio", hosts: hosts)
        #expect(await F.eventually { if case .unreachable = pairing.phase { true } else { false } })
        await pairing.cancel(hosts: hosts)
        #expect(hosts.remotes.isEmpty)
        #expect(pairing.phase == .idle)
        #expect(pairing.followedHost == nil)
    }

    @Test func aConnectedHostStaysOnCancel() async throws {
        let hosts = Self.hosts(FakeHost())
        let pairing = HostPairing(device: "iPhone")
        let added = try pairing.add(link: Self.link(), name: "Studio", hosts: hosts)
        #expect(await F.eventually { pairing.phase == .connected })
        await pairing.cancel(hosts: hosts)
        #expect(pairing.phase == .connected)
        #expect(hosts.remotes.map(\.ref) == [added.ref])
        await hosts.stopAll()
    }

    struct Refused: PermanentConnectError {}

    @Test func aRefusalNamesThisDeviceAndRemovesTheHost() async throws {
        let hosts = Self.hosts(FakeHost(.fail(Refused())))
        let pairing = HostPairing(device: "iPhone")
        try pairing.add(link: Self.link(), name: "Studio", hosts: hosts)
        #expect(await F.eventually { pairing.phase == .failed("Studio refused this iPhone.") })
        #expect(await F.eventually { hosts.remotes.isEmpty })
        #expect(!pairing.isUnderway)
        pairing.clearFailure()
        #expect(pairing.phase == .idle)
    }

    @Test func anExpiredInvitationSaysWhereToMakeANewOne() async throws {
        let hosts = Self.hosts(FakeHost(.fail(RemoteInvitationError.expired)))
        let pairing = HostPairing(device: "iPhone")
        try pairing.add(link: Self.link(), name: "Studio", hosts: hosts)
        #expect(await F.eventually {
            pairing.phase == .failed("Invitation expired. Ask for a new one on Studio (Settings > Remote access > Pair a device…).")
        })
        #expect(await F.eventually { hosts.remotes.isEmpty })
    }

    @Test func aRefusedReinviteKeepsTheHost() async throws {
        let host = FakeHost()
        let hosts = Self.hosts(host)
        let known = try await Self.paired(hosts)
        host.answer = .fail(RemoteInvitationError.used)
        let pairing = HostPairing(device: "iPhone")
        #expect(HostPairing.knownHost(for: Self.link(), hosts: hosts) === known)
        let again = try pairing.add(link: Self.link(), name: nil, hosts: hosts)
        #expect(again === known)
        #expect(pairing.addedHost == nil)
        #expect(await F.eventually { if case .failed(let m) = pairing.phase { m.hasPrefix("Already used.") } else { false } })
        #expect(hosts.remotes.map(\.ref) == [known.ref])
        await hosts.stopAll()
    }

    @Test func cancellingAReinviteDropsItsInvitationAndKeepsTheHost() async throws {
        let host = FakeHost()
        let hosts = Self.hosts(host)
        let known = try await Self.paired(hosts)
        host.answer = .unreachable
        let pairing = HostPairing(device: "iPhone")
        try pairing.add(link: Self.link(), name: nil, hosts: hosts)
        #expect(await F.eventually { host.lastInvitation?.invitation?.token == Self.token })
        await pairing.cancel(hosts: hosts)
        #expect(host.lastInvitation?.invitation == nil)
        #expect(hosts.remotes.map(\.ref) == [known.ref])
        await hosts.stopAll()
    }

    @Test func aHostRemovedElsewhereFailsThePairing() async throws {
        let hosts = Self.hosts(FakeHost(.unreachable))
        let pairing = HostPairing(device: "iPhone")
        let added = try pairing.add(link: Self.link(), name: "Studio", hosts: hosts)
        guard case .remote(let id) = added.ref else {
            Issue.record("not remote")
            return
        }
        try await hosts.removeHost(id)
        #expect(await F.eventually { pairing.phase == .failed(HostPairing.Message.removed) })
        #expect(pairing.followedHost == nil)
        #expect(pairing.addedHost == nil)
    }

    @Test func aRouteAnotherHostHasIsRefusedAndNothingStarts() throws {
        let hosts = Self.hosts(FakeHost())
        try hosts.addHost(name: "Other", url: URL(string: "ws://studio.local:7420")!)
        let pairing = HostPairing(device: "iPhone")
        #expect(throws: HostRegistryError.duplicateURL) { try pairing.add(link: Self.link(), name: "Studio", hosts: hosts) }
        #expect(pairing.phase == .idle)
        #expect(hosts.remotes.count == 1)
    }

    /// From an address (the Mac's Add Host): no link, so an unanswered connect never reads "unreachable".
    @Test func anAddressConnectsAndNeverReadsUnreachable() async throws {
        let host = FakeHost(.unreachable)
        let hosts = Self.hosts(host)
        let pairing = HostPairing(device: "Mac")
        let url = try #require(URL(string: "wss://studio.example.com"))
        let added = try pairing.add(name: "Studio", url: url, headers: [:], hosts: hosts)
        #expect(!pairing.fromLink)
        #expect(pairing.targetRoutes == [url])
        #expect(pairing.addedHost == added.ref)
        #expect(await F.eventually { if case .reconnecting = added.store.connection { true } else { false } })
        #expect(pairing.phase == .connecting)
        host.answer = .connect
        await hosts.reconnect(added.ref)
        #expect(await F.eventually { pairing.phase == .connected })
        await hosts.stopAll()
    }

    @Test func failureCopyNamesTheDevice() {
        #expect(HostPairing.failure(.invitationInvalid, name: "Studio", fromLink: true, device: "iPad")?
            .contains("Settings > Remote access > Pair a device…") == true)
        #expect(HostPairing.Message.removalFailed("disk full") == "The host could not be removed again: disk full")
        let statuses: [RemoteHostStatus] = [
            .pairingDenied, .pairingCodeMismatch, .hostKeyChanged(expected: "a", actual: "b"), .notAuthorized, .deviceKeyUnusable,
        ]
        for status in statuses {
            let text = HostPairing.failure(status, name: "Studio", fromLink: false, device: "iPad")
            #expect(text?.contains("iPad") == true, "\(status)")
            #expect(text?.contains("Mac") == false, "\(status)")
        }
        #expect(HostPairing.failure(.hostKeyChanged(expected: "a", actual: "b"), name: "Studio", fromLink: true, device: "iPad")?
            .hasPrefix("Wrong Mac answered.") == true)
        #expect(HostPairing.failure(.connecting, name: "Studio", fromLink: true, device: "iPad") == nil)
        #expect(HostPairing.codeCheck(code: "123 456", host: "Studio", device: "iPad").contains("this iPad"))
    }
}
