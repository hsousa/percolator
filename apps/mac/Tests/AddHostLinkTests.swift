import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import Percolator_Dev

/// Add Host from an invitation link: what the link field shows before anything connects (`InvitationLinkInput`), and
/// `AddHostModel`'s link mode against a fake host (connects, refuses, or is unreachable).
@MainActor @Suite(.timeLimit(.minutes(1))) struct AddHostLinkTests {
    typealias F = HostScopeFixtures
    /// Not the test-local `PairingLink` (a fake daemon link in PairingPromptTests).
    typealias Link = PercolatorProtocol.PairingLink

    static let key = Data([0x3f, 0x9a, 0x71, 0xc0] + Array(repeating: 0x55, count: 26) + [0xd2, 0xe1])
    static let token = Data(repeating: 0x07, count: InvitationProofs.tokenLength)
    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func link(
        scheme: String = Link.currentScheme, key: Data = key, token: Data = token, expiresAt: Date = now + 300,
        hostName: String? = "Studio", urls: [String] = ["ws://studio.local:7420", "ws://100.64.0.2:7420"]
    ) -> Link {
        Link(scheme: scheme, hostKey: key, token: token, expiresAt: expiresAt, hostName: hostName, urls: urls)
    }

    static func text(_ link: Link = link()) throws -> String { try link.formatted() }

    /// How the fake host answers every connect (changeable mid-test).
    final class FakeHost: Sendable {
        enum Answer: Sendable { case connect, unreachable, fail(any PermanentConnectError) }
        private let state = Mutex<(answer: Answer, invitations: Int, box: PairingInvitationBox?)>((.connect, 0, nil))

        init(_ answer: Answer = .connect) { state.withLock { $0.answer = answer } }

        var answer: Answer {
            get { state.withLock { $0.answer } }
            set { state.withLock { $0.answer = newValue } }
        }

        /// Connectors made with an invitation.
        var invitations: Int { state.withLock { $0.invitations } }
        func invited(_ box: PairingInvitationBox) {
            state.withLock {
                $0.invitations += 1
                $0.box = box
            }
        }

        /// The invitation the latest invited connector pairs from.
        var lastInvitation: PairingInvitationBox? { state.withLock { $0.box } }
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
            local: F.NeverConnects(), registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))
        ) { (_: RemoteHost, invitation: PairingInvitationBox?, _: @escaping @Sendable (RemoteHostStatus) -> Void) -> any DaemonConnecting in
            if let invitation { host.invited(invitation) }
            return HostConnector(host: host)
        }
    }

    static func model(_ link: Link = link()) throws -> AddHostModel {
        let model = AddHostModel()
        model.now = { now }
        model.mode = .link
        model.linkText = try text(link)
        return model
    }

    // MARK: Preview

    @Test func aLinkPreviewsItsHostAddressesAndKey() throws {
        let preview = try #require(InvitationLinkInput.evaluate(try Self.text(), now: Self.now).preview)
        #expect(preview.defaultName == "Studio")
        #expect(preview.routeCount == 2)
        #expect(preview.addresses == "2 addresses")
        #expect(preview.fingerprint == "3f9a 71c0 … d2e1")
        #expect(!preview.looksExpired)
    }

    @Test func aLinkWithoutANameIsNamedAfterItsFirstAddress() throws {
        let text = try Self.text(Self.link(hostName: nil, urls: ["wss://mini.example.com/percolator"]))
        let preview = try #require(InvitationLinkInput.evaluate(text, now: Self.now).preview)
        #expect(preview.defaultName == "mini.example.com")
        #expect(preview.addresses == "1 address")
    }

    @Test func aLinkPastItsExpiryWarnsButStillConnects() throws {
        let model = try Self.model(Self.link(expiresAt: Self.now - 1))
        #expect(model.linkInput.preview?.looksExpired == true)
        #expect(model.canConnect)
    }

    @Test func surroundingWhitespaceIsIgnored() throws {
        #expect(InvitationLinkInput.evaluate("  \(try Self.text())\n", now: Self.now).preview != nil)
        #expect(InvitationLinkInput.evaluate("  \n", now: Self.now) == .empty)
    }

    @Test func aLinkForTheOtherBuildIsRefused() throws {
        let release = try Self.text(Self.link(scheme: Link.releaseScheme))
        #expect(
            InvitationLinkInput.evaluate(release, now: Self.now, scheme: Link.debugScheme)
                == .invalid(InvitationLinkInput.wrongBuild(link: Link.releaseScheme))
        )
        let debug = try Self.text(Self.link(scheme: Link.debugScheme))
        #expect(
            InvitationLinkInput.evaluate(debug, now: Self.now, scheme: Link.releaseScheme)
                == .invalid(InvitationLinkInput.wrongBuild(link: Link.debugScheme))
        )
        #expect(InvitationLinkInput.wrongBuild(link: Link.debugScheme).contains("Percolator Dev"))
        // This build's own links are fine; the model refuses the other build's (no Connect).
        let other = Link.currentScheme == Link.debugScheme ? Link.releaseScheme : Link.debugScheme
        let model = try Self.model(Self.link(scheme: other))
        #expect(model.linkInput.error != nil)
        #expect(!model.canConnect)
    }

    struct Malformed: Sendable, CustomTestStringConvertible {
        let text: String
        let failure: Link.Failure
        var testDescription: String { text }
    }

    nonisolated static let malformed: [Malformed] = [
        Malformed(text: "https://example.com", failure: .notAPairingLink),
        Malformed(text: "percolator-dev://pair", failure: .notAPairingLink),
        Malformed(text: "percolator-dev://pair?v=2&k=a", failure: .unsupportedVersion),
        Malformed(text: "percolator-dev://pair?v=1&k=short", failure: .invalidHostKey),
    ]

    @Test(arguments: malformed)
    func aMalformedLinkSaysWhy(_ c: Malformed) {
        #expect(InvitationLinkInput.evaluate(c.text, now: Self.now) == .invalid(InvitationLinkInput.message(for: c.failure)))
    }

    @Test func everyParseFailureHasItsOwnCopy() {
        let failures: [Link.Failure] = [
            .notAPairingLink, .unsupportedVersion, .invalidHostKey, .invalidToken, .invalidExpiry, .noRoutes,
            .tooManyRoutes, .invalidRoute, .nameTooLong, .tooLong,
        ]
        let messages = Set(failures.map { InvitationLinkInput.message(for: $0) })
        #expect(messages.count == failures.count)
        #expect(InvitationLinkInput.message(for: .unsupportedVersion).contains("needs a newer Percolator"))
    }

    // MARK: Connect enabled

    @Test func connectNeedsAParsedLinkInLinkMode() throws {
        let model = AddHostModel()
        #expect(model.canConnect, "address mode: validated on Connect, as before")
        model.mode = .link
        #expect(!model.canConnect)
        model.linkText = "percolator-dev://nope"
        #expect(!model.canConnect)
        #expect(model.linkInput.error != nil)
        model.linkText = try Self.text()
        #expect(model.canConnect)
    }

    @Test func aNewLinkDefaultsTheNameButTheSameLinkKeepsAnEdit() throws {
        let model = try Self.model()
        #expect(model.name == "Studio")
        model.name = "Office"
        model.linkText = try Self.text() + " "
        #expect(model.name == "Office")
        model.linkText = try Self.text(Self.link(token: Data(repeating: 0x08, count: InvitationProofs.tokenLength), hostName: "Mini"))
        #expect(model.name == "Mini")
    }

    // MARK: Opened from a URL

    @Test func anOpenedLinkPrefillsLinkModeAndNeverConnects() throws {
        let host = FakeHost()
        let hosts = Self.hosts(host)
        let model = AddHostModel()
        model.open(invitation: try Self.text())
        #expect(model.mode == .link)
        #expect(model.name == "Studio")
        #expect(model.phase == .form)
        #expect(hosts.remotes.isEmpty)
        #expect(host.invitations == 0)
    }

    @Test func anOpenedLinkIsIgnoredWhileConnecting() throws {
        let hosts = Self.hosts(FakeHost(.unreachable))
        let text = try Self.text()
        let model = try Self.model()
        try #require(model.submit(hosts: hosts) != nil)
        model.open(invitation: "percolator-dev://other")
        #expect(model.linkText == text)
        #expect(!model.showsForm)
    }

    @Test func anOpenedURLIsTakenOnceAndShownInLinkMode() throws {
        let app = AppModel(options: F.options(), hosts: F.hosts())
        #expect(app.takePendingInvitation() == nil)
        let url = try #require(URL(string: try Self.text()))
        app.openURL(url)
        #expect(app.takePendingInvitation() == url.absoluteString)
        #expect(app.takePendingInvitation() == nil)

        let scene = SceneModel()
        scene.showInvitation(url.absoluteString)
        #expect(scene.addHostInvitation == url.absoluteString)
        #expect(scene.sheet(pairing: false) == .addHost)
        // Never over the pairing prompt: Add Host waits for it.
        #expect(scene.sheet(pairing: true) == .pairing)
    }

    // MARK: Connecting

    @Test func aLinkConnectsWithoutACode() async throws {
        let host = FakeHost()
        let hosts = Self.hosts(host)
        let model = try Self.model()
        model.name = "  Office "
        let added = try #require(model.submit(hosts: hosts))
        #expect(model.phase == .connecting)
        #expect(model.fromLink)
        #expect(model.targetName == "Office")
        #expect(model.addedHost == added.ref)
        #expect(added.remote?.pinnedHostKey == Self.key.base64EncodedString())
        #expect(added.remote?.routes.count == 2)
        #expect(host.invitations == 1)

        #expect(await F.eventually { model.phase == .connected })
        #expect(model.connectedHost == added.ref)
        #expect(model.addedHost == nil)
        await hosts.stopAll()
    }

    @Test func anUnreachableHostStaysWithTryAgain() async throws {
        let host = FakeHost(.unreachable)
        let hosts = Self.hosts(host)
        let model = try Self.model()
        let added = try #require(model.submit(hosts: hosts))
        let expected = AddHostModel.Message.unreachable(name: "Studio", routes: "studio.local:7420 and 100.64.0.2:7420")
        #expect(await F.eventually { model.phase == .unreachable(expected) })
        #expect(!model.showsForm)
        #expect(!model.canConnect)
        #expect(hosts.remotes.map(\.ref) == [added.ref], "kept while the invitation may still be good")

        host.answer = .connect
        await model.retry(hosts: hosts)
        #expect(await F.eventually { model.phase == .connected })
        #expect(model.connectedHost == added.ref)
        await hosts.stopAll()
    }

    @Test func retryIsOnlyForAnUnreachableHost() async throws {
        let hosts = Self.hosts(FakeHost())
        let model = try Self.model()
        await model.retry(hosts: hosts)
        #expect(model.phase == .form)
    }

    @Test func cancellingAnUnreachableNewHostRemovesIt() async throws {
        let hosts = Self.hosts(FakeHost(.unreachable))
        let model = try Self.model()
        try #require(model.submit(hosts: hosts) != nil)
        #expect(await F.eventually { if case .unreachable = model.phase { true } else { false } })
        await model.cancel(hosts: hosts)
        #expect(hosts.remotes.isEmpty)
        #expect(model.phase == .form)
    }

    struct Refusal: Sendable, CustomTestStringConvertible {
        let error: any PermanentConnectError
        let message: String
        var testDescription: String { "\(error)" }
    }

    nonisolated static let refusals: [Refusal] = [
        Refusal(
            error: RemoteInvitationError.expired,
            message: "Invitation expired. Ask for a new one on Studio (Settings > Devices > Pair a device)."
        ),
        Refusal(
            error: RemoteInvitationError.used,
            message: "Already used. If that wasn't you, someone else paired with it. Revoke the new device in Settings > Devices on Studio."
        ),
        Refusal(
            error: RemoteInvitationError.invalid,
            message: "Studio didn't accept this invitation: it was cancelled or replaced. Ask for a new one (Settings > Devices > Pair a device)."
        ),
        Refusal(
            error: RemoteTrustError.hostKeyMismatch(expected: "a", actual: "b"),
            message: "Wrong Mac answered. Its key doesn't match this invitation, so nothing was sent. You might be on an untrusted network."
        ),
    ]

    @Test(arguments: refusals)
    func aRefusedNewHostFailsAndIsRemoved(_ c: Refusal) async throws {
        let hosts = Self.hosts(FakeHost(.fail(c.error)))
        let model = try Self.model()
        try #require(model.submit(hosts: hosts) != nil)
        #expect(await F.eventually { model.phase == .failed(c.message) })
        #expect(await F.eventually { hosts.remotes.isEmpty })
        #expect(model.showsForm)
        #expect(model.canConnect, "the person can try the same link again")
    }

    @Test func aChangedKeyReadsDifferentlyForAnAddress() {
        let status = RemoteHostStatus.hostKeyChanged(expected: "a", actual: "b")
        #expect(AddHostModel.failure(status, name: "Studio") == "Studio presented another key than the one this Mac trusts. Nothing was trusted.")
        #expect(AddHostModel.failure(status, name: "Studio", fromLink: true)?.hasPrefix("Wrong Mac answered.") == true)
    }

    // MARK: Re-invites

    /// A host already paired from an earlier link (same key), connected.
    static func paired(_ hosts: HostsStore) async throws -> HostConnection {
        let first = try hosts.addHost(link: link(token: Data(repeating: 0x01, count: InvitationProofs.tokenLength)), name: "Studio")
        #expect(await F.eventually { first.status == .connected })
        return first
    }

    @Test func aLinkForAKnownHostReinvitesItAndIgnoresTheName() async throws {
        let host = FakeHost()
        let hosts = Self.hosts(host)
        let known = try await Self.paired(hosts)
        let model = try Self.model(Self.link(urls: ["ws://studio.local:7420", "ws://10.0.0.9:7420"]))
        #expect(model.knownHost(hosts: hosts) === known)
        model.name = "this mac"  // Would be refused for a new host: a re-invite keeps the host's own name.
        let again = try #require(model.submit(hosts: hosts))
        #expect(again === known)
        #expect(model.addedHost == nil, "not this sheet's to remove")
        #expect(hosts.remotes.count == 1)
        #expect(known.remote?.routes.count == 3)
        #expect(await F.eventually { model.phase == .connected })
        #expect(model.connectedHost == known.ref)
        await hosts.stopAll()
    }

    @Test func aRefusedReinviteKeepsTheHost() async throws {
        let host = FakeHost()
        let hosts = Self.hosts(host)
        let known = try await Self.paired(hosts)
        host.answer = .fail(RemoteInvitationError.used)
        let model = try Self.model()
        try #require(model.submit(hosts: hosts) != nil)
        #expect(await F.eventually {
            if case .failed(let message) = model.phase { message.hasPrefix("Already used.") } else { false }
        })
        #expect(hosts.remotes.map(\.ref) == [known.ref])
        await model.cancel(hosts: hosts)
        #expect(hosts.remotes.map(\.ref) == [known.ref])
        await hosts.stopAll()
    }

    @Test func cancellingAReinviteKeepsTheHost() async throws {
        let host = FakeHost()
        let hosts = Self.hosts(host)
        let known = try await Self.paired(hosts)
        host.answer = .unreachable
        let model = try Self.model()
        try #require(model.submit(hosts: hosts) != nil)
        #expect(await F.eventually { if case .unreachable = model.phase { true } else { false } })
        await model.cancel(hosts: hosts)
        #expect(hosts.remotes.map(\.ref) == [known.ref])
        await hosts.stopAll()
    }

    // MARK: Refused before connecting

    @Test func aRouteAnotherHostHasIsRefused() throws {
        let hosts = Self.hosts(FakeHost())
        try hosts.addHost(name: "Other", url: URL(string: "ws://studio.local:7420")!)
        let model = try Self.model()
        #expect(model.submit(hosts: hosts) == nil)
        #expect(model.phase == .failed(UserMessage.text(for: HostRegistryError.duplicateURL)))
        #expect(hosts.remotes.count == 1)
    }

    @Test func aNewHostsNameFollowsTheFormsRules() throws {
        let hosts = Self.hosts(FakeHost())
        try hosts.addHost(name: "Studio", url: URL(string: "wss://other.example.com")!)
        let model = try Self.model()
        #expect(model.submit(hosts: hosts) == nil)
        #expect(model.phase == .failed(AddHostModel.Message.duplicateName))
        model.name = "  "
        #expect(model.submit(hosts: hosts) == nil)
        #expect(model.phase == .failed(AddHostModel.Message.name))
        model.name = "This Mac"
        #expect(model.submit(hosts: hosts) == nil)
        #expect(model.phase == .failed(AddHostModel.Message.reservedName))
        #expect(hosts.remotes.count == 1)
    }

    @Test func connectWithoutAUsableLinkSaysWhy() {
        let hosts = Self.hosts(FakeHost())
        let model = AddHostModel()
        model.mode = .link
        #expect(model.submit(hosts: hosts) == nil)
        #expect(model.phase == .failed(AddHostModel.Message.link))
        model.linkText = "https://example.com"
        #expect(model.submit(hosts: hosts) == nil)
        #expect(model.phase == .failed(InvitationLinkInput.message(for: .notAPairingLink)))
        #expect(hosts.remotes.isEmpty)
    }

    // MARK: Review fixes

    /// A refusal the host makes outright (`RemoteHostStatus.notAuthorized`).
    struct Refused: PermanentConnectError {}

    @Test func aReinviteOfABlockedHostThatFailsAtOnceStillFails() async throws {
        // The host is blocked already (from an earlier attempt); the re-invite's new store fails the same way at once.
        let host = FakeHost(.fail(Refused()))
        let hosts = Self.hosts(host)
        let known = try hosts.addHost(link: Self.link(token: Data(repeating: 0x01, count: InvitationProofs.tokenLength)), name: "Studio")
        #expect(await F.eventually { known.status == .notAuthorized })
        let model = try Self.model()
        try #require(model.submit(hosts: hosts) === known)
        #expect(await F.eventually { model.phase == .failed("Studio refused this Mac.") })
        #expect(hosts.remotes.map(\.ref) == [known.ref], "a re-invited host is never removed")
        await hosts.stopAll()
    }

    @Test func aReinvitedHostRemovedElsewhereFailsTheSheet() async throws {
        let host = FakeHost()
        let hosts = Self.hosts(host)
        let known = try await Self.paired(hosts)
        host.answer = .unreachable
        let model = try Self.model()
        try #require(model.submit(hosts: hosts) != nil)
        #expect(model.followedHost == known.ref)
        guard case .remote(let id) = known.ref else {
            Issue.record("not remote")
            return
        }
        try await hosts.removeHost(id)
        #expect(await F.eventually { model.phase == .failed(AddHostModel.Message.removed) })
        #expect(model.followedHost == nil)
        #expect(model.addedHost == nil)
        #expect(model.showsForm)
    }

    @Test func cancellingAReinviteDropsItsInvitation() async throws {
        let host = FakeHost()
        let hosts = Self.hosts(host)
        _ = try await Self.paired(hosts)
        host.answer = .unreachable
        let model = try Self.model()
        try #require(model.submit(hosts: hosts) != nil)
        #expect(await F.eventually { host.lastInvitation?.invitation?.token == Self.token })
        await model.cancel(hosts: hosts)
        #expect(host.lastInvitation?.invitation == nil)
        #expect(hosts.remotes.count == 1)
        await hosts.stopAll()
    }

    @Test func addressModeDropsTheLinksUneditedName() throws {
        let model = try Self.model()
        #expect(model.name == "Studio")
        model.mode = .address
        #expect(model.name.isEmpty)
        model.mode = .link
        #expect(model.name == "Studio", "back to the link: its name again")
        model.name = "Office"
        model.mode = .address
        #expect(model.name == "Office", "an edited name stays")
    }

    @Test func theLinkIsParsedOncePerChange() throws {
        let model = try Self.model()
        #expect(model.linkInput.preview != nil)
        // The expiry check is as of the last change: a later clock doesn't re-parse on read.
        model.now = { Self.now + 3600 }
        #expect(model.linkInput.preview?.looksExpired == false)
        model.linkText = try Self.text() + " "
        #expect(model.linkInput.preview?.looksExpired == true)
    }

    // MARK: Pending invitations

    @Test func anInvitationWaitsWhileSomethingElseIsUp() throws {
        let app = AppModel(options: F.options(), hosts: F.hosts())
        let scene = SceneModel()
        let url = try #require(URL(string: try Self.text()))
        app.openURL(url)
        #expect(!scene.takeInvitation(from: app, active: false), "only the active window takes it")
        scene.newSessionProject = ProjectID(host: HostID(rawValue: "mac"), local: "p")
        #expect(!scene.takeInvitation(from: app, active: true))
        #expect(app.pendingInvitation == url.absoluteString, "kept until New Session goes")
        scene.newSessionProject = nil
        scene.setPresenting("alert", true)
        #expect(!scene.takeInvitation(from: app, active: true))
        scene.setPresenting("alert", false)
        #expect(scene.takeInvitation(from: app, active: true))
        #expect(scene.addHostInvitation == url.absoluteString)
        #expect(scene.showsAddHost)
        #expect(app.pendingInvitation == nil)
    }

    @Test func addHostOpenInSettingsKeepsTheInvitationFromWindows() throws {
        let app = AppModel(options: F.options(), hosts: F.hosts())
        let scene = SceneModel()
        app.detachedAddHostOpen = true
        app.openURL(try #require(URL(string: try Self.text())))
        #expect(!scene.takeInvitation(from: app, active: true), "the open sheet takes it, no second Add Host")
        #expect(!scene.showsAddHost)
        #expect(app.takePendingInvitation() != nil)
    }

    @Test func anInvitationNobodyTakesIsDropped() async throws {
        let app = AppModel(options: F.options(), hosts: F.hosts())
        app.pendingInvitationLifetime = .milliseconds(50)
        app.openURL(try #require(URL(string: try Self.text())))
        #expect(app.pendingInvitation != nil)
        #expect(await F.eventually { app.pendingInvitation == nil })
        #expect(app.takePendingInvitation() == nil)
    }

    @Test func aTakenInvitationIsNotDroppedLater() async throws {
        let app = AppModel(options: F.options(), hosts: F.hosts())
        app.pendingInvitationLifetime = .milliseconds(50)
        let first = try #require(URL(string: try Self.text()))
        app.openURL(first)
        #expect(app.takePendingInvitation() == first.absoluteString)
        // A second link opened later keeps its own full lifetime (the first one's timer is gone).
        app.pendingInvitationLifetime = .seconds(60)
        app.openURL(first)
        try await Task.sleep(for: .milliseconds(150))
        #expect(app.pendingInvitation == first.absoluteString)
    }

    @Test func theDelegateKeepsURLsUntilTheAppIsAttachedThenPassesThemOn() throws {
        // Opened URLs come through the app delegate (no scene, so no new window); launch by URL arrives early.
        let delegate = AppDelegate()
        let early = try #require(URL(string: try Self.text()))
        let late = try #require(URL(string: "percolator-dev://pair?v=9"))
        delegate.application(NSApplication.shared, open: [early])
        var received: [URL] = []
        delegate.attach { received.append($0) }
        #expect(received == [early])
        delegate.attach { _ in Issue.record("a second window's attach replaces nothing") }
        delegate.application(NSApplication.shared, open: [late])
        #expect(received == [early, late])
    }
}
