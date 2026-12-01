import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct AddHostModelTests {
    typealias F = HostScopeFixtures

    /// Plays the remote host's side of pairing: the test reports a status (as `RemoteConnector` would) and decides
    /// how the connect ends (approved: a link; denied/expired: the permanent error).
    final class Pairing: Sendable {
        enum Outcome: Sendable { case approve, fail(RemoteTrustError) }
        private let state = Mutex<(sinks: [@Sendable (RemoteHostStatus) -> Void], outcome: Outcome?)>(([], nil))
        let hostID: String

        init(hostID: String = "studio") { self.hostID = hostID }

        func attach(_ sink: @escaping @Sendable (RemoteHostStatus) -> Void) { state.withLock { $0.sinks.append(sink) } }
        func report(_ status: RemoteHostStatus) { for sink in state.withLock({ $0.sinks }) { sink(status) } }
        func finish(_ outcome: Outcome) { state.withLock { $0.outcome = outcome } }
        var outcome: Outcome? { state.withLock { $0.outcome } }
    }

    struct PairingConnector: DaemonConnecting {
        let pairing: Pairing
        func connect() async throws -> any DaemonLink {
            while true {
                switch pairing.outcome {
                case .approve?: return F.StaticLink(host: pairing.hostID)
                case .fail(let error)?: throw error
                case nil: try await Task.sleep(for: .milliseconds(5))
                }
            }
        }
    }

    static func hosts(_ pairing: Pairing, local: any DaemonConnecting = F.NeverConnects()) -> HostsStore {
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        return HostsStore(local: local, registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))) { _, sink in
            pairing.attach(sink)
            return PairingConnector(pairing: pairing)
        }
    }

    static let info = PairingInfo(id: "p", code: "042137", deviceName: "Laptop", expiresAt: Date(timeIntervalSince1970: 0))

    static func filled(name: String = "Studio", url: String = "wss://studio.example.com/percolator") -> AddHostModel {
        let model = AddHostModel()
        model.name = name
        model.url = url
        return model
    }

    // MARK: Validation

    struct Invalid: Sendable, CustomTestStringConvertible {
        let name: String
        let url: String
        var headers: [AddHostModel.Header] = []
        let message: String
        var testDescription: String { "\(name) / \(url) / \(headers.map(\.name))" }
    }

    nonisolated static let invalid: [Invalid] = [
        Invalid(name: "", url: "wss://studio.example.com", message: AddHostModel.Message.name),
        Invalid(name: "   ", url: "wss://studio.example.com", message: AddHostModel.Message.name),
        Invalid(name: "Studio", url: "", message: AddHostModel.Message.url),
        Invalid(name: "Studio", url: "http://studio.example.com", message: AddHostModel.Message.url),
        Invalid(name: "Studio", url: "studio.example.com", message: AddHostModel.Message.url),
        Invalid(name: "Studio", url: "wss://", message: AddHostModel.Message.url),
        Invalid(
            name: "Studio", url: "wss://studio.example.com",
            headers: [AddHostModel.Header(name: " ", value: "secret")], message: AddHostModel.Message.headerName
        ),
        Invalid(
            name: "Studio", url: "wss://studio.example.com",
            headers: [AddHostModel.Header(name: "CF-Access-Client-Id", value: "a"), AddHostModel.Header(name: "cf-access-client-id", value: "b")],
            message: AddHostModel.Message.duplicateHeader
        ),
    ]

    @Test(arguments: invalid)
    func anInvalidFormFailsWithoutAddingAHost(_ c: Invalid) {
        let pairing = Pairing()
        let hosts = Self.hosts(pairing)
        let model = Self.filled(name: c.name, url: c.url)
        model.headers = c.headers
        #expect(model.submit(hosts: hosts) == nil)
        #expect(model.phase == .failed(c.message))
        #expect(model.showsForm)
        #expect(hosts.remotes.isEmpty)
    }

    @Test func blankHeaderRowsAreIgnoredAndHeadersReachTheRegistry() throws {
        let hosts = Self.hosts(Pairing())
        let model = Self.filled()
        model.headers = [
            AddHostModel.Header(name: "", value: ""),
            AddHostModel.Header(name: " CF-Access-Client-Id ", value: "id"),
        ]
        let added = try #require(model.submit(hosts: hosts))
        #expect(added.remote?.hasHeaderSecrets == true)
        #expect(added.remote?.name == "Studio")
    }

    @Test func aDuplicateURLShowsTheRegistrysMessageAndReturnsToTheForm() throws {
        let hosts = Self.hosts(Pairing())
        try hosts.addHost(name: "Existing", url: URL(string: "wss://studio.example.com/percolator")!)
        let model = Self.filled()
        #expect(model.submit(hosts: hosts) == nil)
        #expect(model.phase == .failed(ErrorMessage.text(for: HostRegistryError.duplicateURL)))
        #expect(model.showsForm)
        #expect(hosts.remotes.count == 1)
    }

    // MARK: Pairing

    @Test func aHostPairsThenConnects() async throws {
        let pairing = Pairing()
        let hosts = Self.hosts(pairing)
        let model = Self.filled()
        let added = try #require(model.submit(hosts: hosts))
        #expect(model.phase == .connecting)
        #expect(!model.showsForm)
        #expect(model.addedHost == added.ref)

        pairing.report(.awaitingPairing(Self.info))
        #expect(await F.eventually { model.phase == .awaiting(code: "042137") })

        pairing.finish(.approve)
        #expect(await F.eventually { model.phase == .connected })
        #expect(model.connectedHost == added.ref)
        #expect(model.addedHost == nil)
        #expect(hosts.remotes.map(\.ref) == [added.ref])
        await hosts.stopAll()
    }

    @Test func submitTwiceAddsOneHost() throws {
        let hosts = Self.hosts(Pairing())
        let model = Self.filled()
        #expect(model.submit(hosts: hosts) != nil)
        #expect(model.submit(hosts: hosts) == nil)
        #expect(hosts.remotes.count == 1)
        #expect(model.phase == .connecting)
    }

    struct Refusal: Sendable, CustomTestStringConvertible {
        let error: RemoteTrustError
        let message: String
        var testDescription: String { "\(error)" }
    }

    nonisolated static let refusals: [Refusal] = [
        Refusal(error: .pairingDenied, message: "Studio declined this Mac."),
        Refusal(error: .pairingExpired, message: "Nobody approved on Studio in time."),
        Refusal(
            error: .pairingCodeMismatch,
            message: "The code Studio reported isn't the one this Mac showed: someone may be in the middle. Nothing was trusted."
        ),
    ]

    @Test(arguments: refusals)
    func aRefusedPairingFailsAndForgetsTheHost(_ c: Refusal) async throws {
        let pairing = Pairing()
        let hosts = Self.hosts(pairing)
        let model = Self.filled()
        try #require(model.submit(hosts: hosts) != nil)
        pairing.report(.awaitingPairing(Self.info))
        #expect(await F.eventually { model.phase == .awaiting(code: "042137") })

        pairing.finish(.fail(c.error))
        #expect(await F.eventually { model.phase == .failed(c.message) })
        #expect(model.showsForm)
        // The half-added host doesn't linger, so Connect can try again with the same URL.
        #expect(await F.eventually { hosts.remotes.isEmpty })
        #expect(hosts.registry.hosts.isEmpty)
        #expect(model.addedHost == nil)
    }

    @Test func theCodeIsPresentedAsACheckNotAGuarantee() {
        #expect(AddHostModel.codeCheck(code: "042137", host: "Studio") == "Check that 042137 is also shown on Studio, and approve there only if you recognise this Mac. The code is a check, not a guarantee.")
    }

    @Test func otherFailuresHaveMessagesToo() {
        #expect(AddHostModel.failure(.hostKeyChanged(expected: "a", actual: "b"), name: "Studio") != nil)
        #expect(AddHostModel.failure(.notAuthorized, name: "Studio") == "Studio refused this Mac.")
        #expect(AddHostModel.failure(.versionMismatch, name: "Studio") == "Studio runs an older Percolator than this Mac accepts. Update it there first.")
        #expect(AddHostModel.failure(.appOutdated, name: "Studio") == "Studio runs a newer Percolator than this Mac accepts. Update Percolator here first.")
        #expect(AddHostModel.failure(.connecting, name: "Studio") == nil)
        #expect(AddHostModel.failure(.connected, name: "Studio") == nil)
        #expect(AddHostModel.failure(.awaitingPairing(Self.info), name: "Studio") == nil)
    }

    @Test func cancelWhileAwaitingRemovesTheHost() async throws {
        let pairing = Pairing()
        let hosts = Self.hosts(pairing)
        let model = Self.filled()
        try #require(model.submit(hosts: hosts) != nil)
        pairing.report(.awaitingPairing(Self.info))
        #expect(await F.eventually { model.phase == .awaiting(code: "042137") })

        await model.cancel(hosts: hosts)
        #expect(hosts.remotes.isEmpty)
        #expect(hosts.registry.hosts.isEmpty)
        #expect(model.phase == .form)
        #expect(model.addedHost == nil)
        // A late approval changes nothing.
        pairing.finish(.approve)
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.phase == .form)
    }

    @Test func cancelWhileConnectingRemovesTheHost() async throws {
        let hosts = Self.hosts(Pairing())
        let model = Self.filled()
        try #require(model.submit(hosts: hosts) != nil)
        await model.cancel(hosts: hosts)
        #expect(hosts.remotes.isEmpty)
    }

    @Test func cancelWithNothingAddedOrOnceConnectedKeepsEveryHost() async throws {
        let pairing = Pairing()
        let hosts = Self.hosts(pairing)
        let idle = Self.filled()
        await idle.cancel(hosts: hosts)
        #expect(hosts.remotes.isEmpty)

        let model = Self.filled()
        try #require(model.submit(hosts: hosts) != nil)
        pairing.finish(.approve)
        #expect(await F.eventually { model.phase == .connected })
        await model.cancel(hosts: hosts)
        #expect(hosts.remotes.count == 1)
        #expect(model.phase == .connected)
        await hosts.stopAll()
    }

    @Test func aHostIDConflictStillConnects() async throws {
        // This Mac and the new host report the same HostID: the add succeeds and the sidebar warns (host-id-conflict).
        let pairing = Pairing(hostID: "same")
        let hosts = Self.hosts(pairing, local: F.Connects(host: "same"))
        hosts.startAll()
        let model = Self.filled()
        let added = try #require(model.submit(hosts: hosts))
        pairing.finish(.approve)
        #expect(await F.eventually { model.phase == .connected })
        #expect(added.hostIDConflict)
        #expect(HostStateModel(added) == .hostIDConflict(name: "Studio"))
        await hosts.stopAll()
    }

    // MARK: App

    @Test func anAddedHostHasItsScopeAtOnce() throws {
        let hosts = F.hosts()
        let app = AppModel(options: F.options(), hosts: hosts)
        let added = try hosts.addHost(name: "Studio", url: F.url("studio"))
        app.hostAdded(added)
        #expect(app.scope(for: added.ref)?.connection === added)
    }

    @Test func theAddHostRequestIsTakenOnce() {
        let app = AppModel(options: F.options(), hosts: F.hosts())
        #expect(!app.takeAddHostRequest())
        app.addHostRequest = true
        #expect(app.takeAddHostRequest())
        #expect(!app.takeAddHostRequest())
    }

    // MARK: Names, removal failures, removal elsewhere

    @Test func aNameEqualToThisMacsIsRefused() {
        let hosts = Self.hosts(Pairing())
        let model = Self.filled(name: "  this MAC ")
        #expect(model.submit(hosts: hosts) == nil)
        #expect(model.phase == .failed(AddHostModel.Message.reservedName))
        #expect(hosts.remotes.isEmpty)
    }

    @Test func aNameOfAnExistingHostIsRefusedIgnoringCase() throws {
        let hosts = Self.hosts(Pairing())
        try hosts.addHost(name: "Studio", url: URL(string: "wss://other.example.com")!)
        let model = Self.filled(name: " STUDIO")
        #expect(model.submit(hosts: hosts) == nil)
        #expect(model.phase == .failed(AddHostModel.Message.duplicateName))
        #expect(hosts.remotes.count == 1)
    }

    @Test func aRemovalThatFailsIsShownWithTheRefusal() async throws {
        let pairing = Pairing()
        let directory = F.directory()
        let registry = HostRegistry(file: directory.appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(local: F.NeverConnects(), registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))) { _, sink in
            pairing.attach(sink)
            return PairingConnector(pairing: pairing)
        }
        let model = Self.filled()
        try #require(model.submit(hosts: hosts) != nil)
        pairing.report(.awaitingPairing(Self.info))
        #expect(await F.eventually { model.phase == .awaiting(code: "042137") })

        // The hosts file can't be saved any more, so the registry keeps the host.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        pairing.finish(.fail(.pairingDenied))
        #expect(await F.eventually {
            guard case .failed(let message) = model.phase else { return false }
            return message.hasPrefix("Studio declined this Mac. The host could not be removed again:")
        })
    }

    @Test func aHostRemovedElsewhereWhileWaitingFailsTheSheet() async throws {
        let pairing = Pairing()
        let hosts = Self.hosts(pairing)
        let model = Self.filled()
        let added = try #require(model.submit(hosts: hosts))
        pairing.report(.awaitingPairing(Self.info))
        #expect(await F.eventually { model.phase == .awaiting(code: "042137") })

        guard case .remote(let id) = added.ref else {
            Issue.record("not remote")
            return
        }
        try await hosts.removeHost(id)
        #expect(await F.eventually { model.phase == .failed(AddHostModel.Message.removed) })
        #expect(model.showsForm)
        #expect(model.addedHost == nil)
    }
}
