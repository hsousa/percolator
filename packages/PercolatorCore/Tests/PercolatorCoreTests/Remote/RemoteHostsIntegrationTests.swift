import CryptoKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

// Issue #157 end to end: the client's `HostsStore` (registry, `RemoteConnector`, per-host `DaemonStore`) against a
// real daemon over its loopback listener. Pairing is approved by a local client, as the person would on the host.

private struct HostsHome {
    let temp: TempDir
    let paths: PercolatorPaths
    /// The client side: its hosts file and secrets (device key, header secrets) outlive any one `HostsStore`.
    let hostsFile: URL
    let secrets = InMemorySecretStore()

    init() throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        hostsFile = temp.url.appending(path: "client/hosts.json")
        try paths.createRoot()
        try configure(port: nil)
    }

    /// No port: the default one, which `daemon()` never binds (`remoteAnyPort`).
    func configure(port: UInt16?) throws {
        let entry = port.map { #", "port": \#($0)"# } ?? ""
        try Data(#"{"remote": {"enabled": true, "bind": ["127.0.0.1"]\#(entry)}}"#.utf8).write(to: paths.configFile)
    }

    /// `anyPort` false binds the configured port (a restart on the port the daemon bound before).
    func daemon(anyPort: Bool = true) async throws -> Daemon {
        let home = temp.url.path
        let path = try StubClaude.path(in: temp.url)
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { ["PATH": path, "HOME": home] }, terminalShell: nil, registry: ProcessGroupRegistry(),
            remoteAnyPort: anyPort
        )
        try await daemon.start()
        return daemon
    }

    /// The daemon's public static key (base64), as a client pins it.
    func publicHostKey() throws -> String {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(contentsOf: paths.hostKeyFile)).publicKey.rawRepresentation.base64EncodedString()
    }

    func local() async throws -> DaemonClient {
        try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test).client
    }

    /// A fresh client over the persisted registry and secrets (an app relaunch).
    @MainActor
    func hostsStore() -> HostsStore {
        HostsStore(
            local: SocketConnector(socket: paths.socket, clientKind: .test), registry: HostRegistry(file: hostsFile, secrets: secrets),
            identity: DeviceIdentity(secrets: secrets), deviceName: "Laptop", backoff: Backoff(initial: .milliseconds(50), maximum: .milliseconds(200))
        )
    }
}

/// The next pairing the daemon announces to its local clients (other notices are skipped).
private func nextPairing(_ events: inout AsyncStream<SequencedEvent>.AsyncIterator) async -> PairingInfo? {
    while let event = await events.next()?.event {
        if case .pairingRequested(let info) = event { return info }
    }
    return nil
}

private func devices(_ local: DaemonClient) async throws -> [Device] {
    guard case .devices(let devices) = try await local.request(.deviceList) else { throw ClientError.unexpectedResponse }
    return devices
}

@MainActor
private func awaitingPairing(_ connection: HostConnection) -> PairingInfo? {
    if case .awaitingPairing(let info) = connection.status { return info }
    return nil
}

/// `pollUntil` for main-actor state (the stores'), checked on the main actor.
@MainActor
private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    await waitFor(condition)
}

@MainActor
private func isConnected(_ store: DaemonStore) -> Bool {
    if case .connected = store.connection { return true }
    return false
}

@MainActor
private func isBlocked(_ store: DaemonStore) -> Bool {
    if case .blocked = store.connection { return true }
    return false
}

@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteHostsIntegrationTests {
    @Test func aHostPairsMirrorsReconnectsAfterRelaunchRepairsAfterRevokeAndRetrustsANewKey() async throws {
        let home = try HostsHome()
        defer { home.temp.remove() }
        var daemon = try await home.daemon()
        let port = try #require(await daemon.remoteBoundPorts.first)
        var local = try await home.local()
        var events = local.events.makeAsyncIterator()
        let repo = try await GitFixture.makeRepository(in: home.temp.url)

        // Add: first contact pins the key, then pairing shows the code the client derived from its own handshake
        // (the daemon's, `info.code`, derived from the same handshake) until the person approves.
        var hosts = home.hostsStore()
        hosts.startAll()
        let added = try hosts.addHost(name: "Studio", url: try #require(URL(string: "ws://127.0.0.1:\(port)")))
        let id = try #require(added.remote?.id)
        let info = try #require(await nextPairing(&events))
        #expect(await eventually { awaitingPairing(added) == info })
        let hostKey = try home.publicHostKey()
        #expect(hosts.registry.host(id)?.pinnedHostKey == hostKey)
        #expect(try await local.request(.pairingApprove(id: info.id)) == .pairing(info))
        #expect(await eventually { added.status == .connected })
        #expect(try await devices(local).map(\.name) == ["Laptop"])

        // The host's store mirrors the daemon: a project and session added locally arrive over the remote link.
        guard case .project(let project) = try await local.request(.projectAdd(ProjectAddParams(path: repo.path))) else {
            Issue.record("expected a project"); return
        }
        guard case let .sessionCreated(sessionCreated) = try await local.request(.sessionCreate(SessionCreateParams(projectID: project.id, name: "work", workspace: .root))), case let session = sessionCreated.session else {
            Issue.record("expected a session"); return
        }
        #expect(await eventually { added.store.projects.map(\.id) == [project.id] && added.store.sessions.map(\.id).contains(session.id) })

        // Relaunch: a new HostsStore over the same file and secrets connects straight away (known device, pin matches).
        await hosts.stopAll()
        hosts = home.hostsStore()
        hosts.startAll()
        let relaunched = try #require(hosts.connection(for: .remote(id)))
        #expect(await eventually { relaunched.status == .connected })
        #expect(await eventually { relaunched.store.projects.map(\.id) == [project.id] })
        #expect(hosts.registry.host(id)?.pinnedHostKey == hostKey)
        let device = try #require(try await devices(local).first)

        // Revoke on the host: the live connection drops and the device asks to pair again.
        #expect(try await local.request(.deviceRevoke(id: device.id)) == .accepted)
        let again = try #require(await nextPairing(&events))
        #expect(again.id != info.id)
        #expect(await eventually { awaitingPairing(relaunched) == again })
        #expect(!isConnected(relaunched.store))
        _ = try await local.request(.pairingApprove(id: again.id))
        #expect(await eventually { relaunched.status == .connected })

        // The host is reinstalled on the same port (new host key, no devices): the pin blocks the store until the
        // person re-trusts, then the device pairs again with the new host.
        await local.close()
        await daemon.stop()
        try FileManager.default.removeItem(at: home.paths.remoteRoot)
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: home.paths.databaseFile.path + suffix) }
        try home.configure(port: port)
        daemon = try await home.daemon(anyPort: false)
        #expect(await daemon.remoteBoundPorts == [port])
        let newKey = try home.publicHostKey()
        #expect(newKey != hostKey)
        #expect(await eventually { isBlocked(relaunched.store) })
        #expect(relaunched.status == .hostKeyChanged(expected: hostKey, actual: newKey))
        #expect(relaunched.changedHostKey == newKey)
        #expect(hosts.registry.host(id)?.pinnedHostKey == hostKey)

        local = try await home.local()
        events = local.events.makeAsyncIterator()
        try await hosts.retrust(id)
        #expect(hosts.registry.host(id)?.pinnedHostKey == newKey)
        let repaired = try #require(await nextPairing(&events))
        #expect(await eventually { awaitingPairing(relaunched) == repaired })
        _ = try await local.request(.pairingApprove(id: repaired.id))
        #expect(await eventually { relaunched.status == .connected })

        await hosts.stopAll()
        await local.close()
        await daemon.stop()
    }

    /// #162: a man in the middle runs its own handshake with each end, so the code the host derives (and sends) is
    /// not the one the device derives: the device refuses to pair instead of showing the host's code.
    @Test func aManInTheMiddleIsCaughtByThePairingCode() async throws {
        let home = try HostsHome()
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        let port = try #require(await daemon.remoteBoundPorts.first)
        let local = try await home.local()
        var events = local.events.makeAsyncIterator()
        let url = try #require(URL(string: "ws://127.0.0.1:\(port)"))
        let shown = Mutex<[RemoteHostStatus]>([])
        let connector = RemoteConnector(
            hostID: "studio", url: url, identity: DeviceIdentity(secrets: InMemorySecretStore()),
            pinnedKey: { nil }, pin: { _ in }, deviceName: "Laptop", clientKind: .test,
            dialer: relayingDialer(to: url), status: { status in shown.withLock { $0.append(status) } }
        )
        await #expect(throws: RemoteTrustError.pairingCodeMismatch) { _ = try await connector.connect() }
        // The host was asked (for the relay's key), with a code the device never showed.
        #expect(await nextPairing(&events) != nil)
        #expect(shown.withLock { $0 } == [.connecting, .pairingCodeMismatch])
        await local.close()
        await daemon.stop()
    }
}

/// A man in the middle: its own Noise endpoint on each leg (responder to the device, initiator to the host, each with
/// its own key), relaying the decrypted frames between them.
private func relayingDialer(to host: URL) -> RemoteConnector.Dialer {
    { _, headers in
        let (deviceEnd, relayEnd) = LoopbackTransport.pair()
        let towardDevice = SecureTransport(base: relayEnd, role: .responder, staticKey: .init())
        let towardHost = SecureTransport(
            base: try await WebSocketTransport.connect(url: host, headers: headers), role: .initiator, staticKey: .init()
        )
        Task {
            do {
                async let device: Void = towardDevice.start()
                async let host: Void = towardHost.start()
                _ = try await (device, host)
            } catch {
                towardDevice.cancel()
                towardHost.cancel()
                return
            }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await relay(towardDevice, to: towardHost) }
                group.addTask { await relay(towardHost, to: towardDevice) }
            }
        }
        return deviceEnd
    }
}

/// Forwards `source`'s frames to `destination` until either ends, then ends both.
private func relay(_ source: SecureTransport, to destination: SecureTransport) async {
    do {
        for try await frame in source.frames { try await destination.send(frame) }
    } catch {}
    source.cancel()
    destination.cancel()
}
