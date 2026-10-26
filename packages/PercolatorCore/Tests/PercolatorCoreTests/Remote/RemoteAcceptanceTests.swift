import CryptoKit
import Foundation
import Network
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

// Issue #155 acceptance, end to end over a real loopback `WebSocketListener` + `SecureTransport`. Behaviours the
// gate/listener/daemon suites already cover over real sockets (approve, bind failure, restart) are not repeated.

private struct Home {
    let temp: TempDir
    let paths: PercolatorPaths

    init(devicesJSON: String? = nil) throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        try Data(#"{"remote": {"enabled": true, "bind": ["127.0.0.1"], "port": 0}}"#.utf8).write(to: paths.configFile)
        if let devicesJSON {
            try FileManager.default.createDirectory(at: paths.devicesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(devicesJSON.utf8).write(to: paths.devicesFile)
        }
    }

    func daemon() async throws -> Daemon {
        try await Daemon(paths: paths, version: "test", environment: { [:] }, terminalShell: nil, registry: ProcessGroupRegistry())
    }

    func local() async throws -> DaemonClient {
        try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test).client
    }
}

private func secureDial(port: UInt16, key: Curve25519.KeyAgreement.PrivateKey) async throws -> SecureTransport {
    let ws = try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
    let secure = SecureTransport(base: ws, role: .initiator, staticKey: key)
    try await secure.start()
    return secure
}

private func pairingHello(_ peer: Peer) async throws -> PairingInfo {
    let response = try await peer.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, deviceName: "Phone")))
    guard case .pairing(let info) = response else { throw PeerError.unexpected("\(response)") }
    return info
}

/// Dials with a raw WebSocket `NWConnection` carrying `headers`; true once it became ready.
private func rawDial(port: UInt16, headers: [String: String]) async -> (NWConnection, Bool) {
    let connection = NWConnection(to: .url(URL(string: "ws://127.0.0.1:\(port)")!), using: WebSocketTransport.parameters(tls: false, headers: headers))
    let ready: Bool = await withCheckedContinuation { continuation in
        let done = Locked(false)
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed, .waiting, .cancelled:
                if done.set(true) { return }
                continuation.resume(returning: state == .ready)
            default: break
            }
        }
        connection.start(queue: .global())
    }
    return (connection, ready)
}

private final class Locked: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    /// Sets the value and returns the previous one.
    func set(_ new: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let old = value
        value = new
        return old
    }
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteAcceptanceTests {
    @Test func denyOverTheRealListenerClosesAndStoresNothing() async throws {
        let home = try Home()
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let port = try #require(await daemon.remoteBoundPorts.first)
        let local = try await home.local()
        var events = local.events.makeAsyncIterator()

        let remote = Peer(try await secureDial(port: port, key: .init()))
        let info = try await pairingHello(remote)
        #expect(await events.next()?.event == .pairingRequested(info))
        #expect(try await local.request(.pairingDeny(id: info.id)) == .pairing(info))
        #expect(try await remote.event() == .pairingResult(PairingResult(id: info.id, outcome: .denied)))
        #expect(await remote.closes())
        guard case .devices(let devices) = try await local.request(.deviceList) else { Issue.record("expected devices"); return }
        #expect(devices.isEmpty)
        await local.close()
        await daemon.stop()
    }

    /// Timeout over real sockets; the pending connection hears nothing but the result.
    @Test func timeoutOverTheRealListenerIsTheOnlyThingAPendingConnectionHears() async throws {
        let f = try await RemoteFixture()
        let listener = RemoteListener(config: ResolvedRemote(enabled: true, bind: ["127.0.0.1"], port: 0), server: f.server, service: f.remote)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let local = try await f.local()

        let remote = Peer(try await secureDial(port: port, key: .init()))
        let info = try await pairingHello(remote)
        // Something local clients hear meanwhile must not reach the pending connection.
        #expect(try await local.event() == .pairingRequested(info))
        await f.store.publishNotice(.devicesUpdated([]))
        await f.clock.waitForSleepers()
        f.clock.advance(by: .seconds(120))
        #expect(try await remote.event() == .pairingResult(PairingResult(id: info.id, outcome: .expired)))
        #expect(await remote.closes())
        #expect(await f.devices.all().isEmpty)
        await listener.stop()
        await f.finish()
    }

    @Test func olderDevicesFileLoadsAndItsDeviceConnectsThroughDaemonClient() async throws {
        let key = Curve25519.KeyAgreement.PrivateKey()
        let b64 = key.publicKey.rawRepresentation.base64EncodedString()
        let home = try Home(devicesJSON: #"{"version":1,"devices":[{"id":"d-aaaa0001","name":"Old","publicKey":"\#(b64)","addedAt":"2026-01-01T00:00:00Z"}]}"#)
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let port = try #require(await daemon.remoteBoundPorts.first)
        let (client, welcome) = try await DaemonClient.connect(transport: try await secureDial(port: port, key: key), clientKind: .ios)
        #expect(welcome.protocolVersion == ProtocolVersion.current)
        #expect(await daemon.remoteStatus.connections == 1)
        // Full local authority except pairing: a remote cannot approve or deny.
        if case .failure = try await client.request(.pairingApprove(id: "x")) {} else { Issue.record("expected a refusal") }
        await client.close()
        await daemon.stop()
    }

    @Test func originBearingUpgradeIsRejectedBeforeAnyConnectionExists() async throws {
        let home = try Home()
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let port = try #require(await daemon.remoteBoundPorts.first)

        let (hostile, ready) = await rawDial(port: port, headers: ["Origin": "https://evil.example"])
        defer { hostile.cancel() }
        #expect(!ready)
        #expect(await daemon.remoteStatus.connections == 0)

        // A clean dial still pairs.
        let remote = Peer(try await secureDial(port: port, key: .init()))
        let info = try await pairingHello(remote)
        #expect(info.code.count == 6)
        await daemon.stop()
    }

    /// Revoke from a local client closes the live remote DaemonClient, the local client hears `devices`, and the
    /// revoked key lands in pairing again.
    @Test func revokeClosesTheLiveRemoteClientAndTheDeviceRepairs() async throws {
        let home = try Home()
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let port = try #require(await daemon.remoteBoundPorts.first)
        let local = try await home.local()
        var localEvents = local.events.makeAsyncIterator()
        let key = Curve25519.KeyAgreement.PrivateKey()

        let first = Peer(try await secureDial(port: port, key: key))
        let info = try await pairingHello(first)
        #expect(await localEvents.next()?.event == .pairingRequested(info))
        _ = try await local.request(.pairingApprove(id: info.id))
        #expect(try await first.event() == .pairingResult(PairingResult(id: info.id, outcome: .approved)))
        first.transport.cancel() // the approved connection is done; the device reconnects below
        // The result notice and the new list arrive in no fixed order.
        var paired: [Device] = []
        while paired.isEmpty, let event = await localEvents.next()?.event {
            if case .devicesUpdated(let list) = event { paired = list }
        }
        let device = try #require(paired.first)

        let (remote, _) = try await DaemonClient.connect(transport: try await secureDial(port: port, key: key), clientKind: .ios)
        var remoteEvents = remote.events.makeAsyncIterator()
        #expect(await daemon.remoteStatus.connections == 1)

        #expect(try await local.request(.deviceRevoke(id: device.id)) == .accepted)
        var revokedList: [Device]?
        while revokedList == nil, let event = await localEvents.next()?.event {
            guard case .devicesUpdated(let list) = event else { continue }
            // The connect published the device connected before the revoke.
            if list.count == 1, list.first?.id == device.id, list.first?.connected == true { continue }
            revokedList = list
        }
        #expect(revokedList == [])
        // The live remote connection ends.
        while await remoteEvents.next() != nil {}
        #expect(await pollUntil { await remote.isClosed })
        #expect(await pollUntil { await daemon.remoteStatus.connections == 0 })

        // Same key again: unknown, so pairing.
        let again = Peer(try await secureDial(port: port, key: key))
        #expect(try await pairingHello(again).code.count == 6)
        await local.close()
        await daemon.stop()
    }
}
