import CryptoKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A daemon home under a temp directory, optionally with a global `config.json`.
private struct DaemonHome {
    let temp: TempDir
    let paths: PercolatorPaths

    init(config: String? = nil) throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        if let config { try Data(config.utf8).write(to: paths.configFile) }
    }

    /// No port: the default one, which `daemon()` never binds (`remoteAnyPort`).
    static func remoteConfig(bind: [String] = ["127.0.0.1"], port: UInt16? = nil) -> String {
        let addresses = bind.map { "\"\($0)\"" }.joined(separator: ", ")
        let entry = port.map { #", "port": \#($0)"# } ?? ""
        return #"{"remote": {"enabled": true, "bind": [\#(addresses)]\#(entry)}}"#
    }

    /// `anyPort` false binds the configured port, as the daemon executable does.
    func daemon(anyPort: Bool = true) async throws -> Daemon {
        try await Daemon(
            paths: paths, version: "test", environment: { [:] }, terminalShell: nil, registry: ProcessGroupRegistry(), remoteAnyPort: anyPort
        )
    }

    func local() async throws -> DaemonClient {
        try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test).client
    }
}

private func remoteStatus(_ client: DaemonClient) async throws -> RemoteStatus? {
    guard case .remoteStatus(let status) = try await client.request(.remoteStatus) else { return nil }
    return status
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteDaemonTests {
    /// #1131: the daemon answers `push.test` from its push sender: nothing registered, nothing sent; an unknown device
    /// is `notFound`.
    @Test func aPushTestReachesTheSender() async throws {
        let home = try DaemonHome()
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let client = try await home.local()
        #expect(try await client.request(.pushTest(PushTestParams())) == .pushTest([]))
        guard case .failure(let error) = try await client.request(.pushTest(PushTestParams(deviceID: "d-00000000"))) else {
            Issue.record("expected notFound")
            await client.close()
            await daemon.stop()
            return
        }
        #expect(error.code == .notFound)
        await client.close()
        await daemon.stop()
    }

    @Test func remoteOffByDefaultListensNowhereAndMakesNoHostKey() async throws {
        let home = try DaemonHome()
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        #expect(await daemon.remoteBoundPorts.isEmpty)
        let client = try await home.local()
        #expect(try await remoteStatus(client) == RemoteStatus(enabled: false, listening: [], failure: nil, connections: 0, invitationOnly: false, bind: [], port: ResolvedRemote.defaultPort, networks: []))
        #expect(!FileManager.default.fileExists(atPath: home.paths.hostKeyFile.path))
        await client.close()
        await daemon.stop()
    }

    @Test func enabledWithoutAddressesListensNowhereAndSaysWhy() async throws {
        let home = try DaemonHome(config: #"{"remote": {"enabled": true, "bind": []}}"#)
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        #expect(await daemon.remoteBoundPorts.isEmpty)
        #expect(await daemon.remoteStatus == RemoteStatus(
            enabled: true, listening: [], failure: "remote is enabled but no network or bind address is configured", connections: 0,
            invitationOnly: false, bind: [], port: ResolvedRemote.defaultPort, networks: []
        ))
        #expect(!FileManager.default.fileExists(atPath: home.paths.hostKeyFile.path))
        await daemon.stop()
    }

    /// #974: the name set with `host.setSetting` is in the welcome and the next pairing link; the host id is unchanged.
    @Test func theHostsNameReachesTheSnapshotAndPairingLinks() async throws {
        let home = try DaemonHome(config: DaemonHome.remoteConfig())
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let client = try await home.local()
        let id = daemon.hostID
        for name in ["Studio", "Renamed"] {
            #expect(try await client.request(.hostSetSetting(HostSettingParams(key: HostSettingKey.hostName, value: .string(name)))) == .accepted)
            guard case .invitation(let invitation) = try await client.request(.invitationCreate) else {
                Issue.record("expected an invitation"); break
            }
            #expect(try PairingLink.parse(invitation.link).hostName == name)
            let other = try await DaemonClient.connect(socketPath: home.paths.socket, clientKind: .test)
            #expect(other.welcome.snapshot.hostSettings?.name == name)
            await other.client.close()
        }
        #expect(daemon.hostID == id)
        await client.close()
        await daemon.stop()
    }

    /// A daemon started with remote access off turns it on and off over a local connection, without a restart.
    @Test func configureOverALocalConnectionAppliesLive() async throws {
        // `daemon()` binds any port (a configured number that really binds, taken: `bindFailureIsReported…`).
        let home = try DaemonHome(config: #"{"remote": {"enabled": false, "bind": ["127.0.0.1"]}}"#)
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        #expect(await daemon.remoteBoundPorts.isEmpty)
        let client = try await home.local()

        guard case .remoteStatus(let on) = try await client.request(.remoteConfigure(RemoteConfigureParams(enabled: true))) else {
            Issue.record("expected a status"); await client.close(); await daemon.stop(); return
        }
        #expect(on.enabled)
        let port = try #require(await daemon.remoteBoundPorts.first)
        #expect(on.listening == ["127.0.0.1:\(port)"])
        #expect(FileManager.default.fileExists(atPath: home.paths.hostKeyFile.path))
        let stored = try JSONSerialization.jsonObject(with: Data(contentsOf: home.paths.configFile)) as? [String: Any]
        #expect((stored?["remote"] as? [String: Any])?["enabled"] as? Bool == true)
        // A paired device can reach it.
        let key = Curve25519.KeyAgreement.PrivateKey()
        _ = try await daemon.remote.devices.add(name: "Phone", key: key.publicKey.rawRepresentation)
        let (remote, _) = try await dialRemote(port: port, key: key)
        try await remote.hello()

        guard case .remoteStatus(let off) = try await client.request(.remoteConfigure(RemoteConfigureParams(enabled: false))) else {
            Issue.record("expected a status"); await client.close(); await daemon.stop(); return
        }
        #expect(!off.enabled)
        #expect(off.listening.isEmpty)
        #expect(await daemon.remoteBoundPorts.isEmpty)
        #expect(await remote.closes())
        await client.close()
        await daemon.stop()
    }

    /// `remote/` is made private by the daemon itself, whether remote access is on or not.
    @Test(arguments: [false, true]) func daemonTightensALooseRemoteDirectory(enabled: Bool) async throws {
        let home = try DaemonHome(config: enabled ? DaemonHome.remoteConfig() : nil)
        defer { home.temp.remove() }
        try FileManager.default.createDirectory(at: home.paths.remoteRoot, withIntermediateDirectories: true)
        chmod(home.paths.remoteRoot.path, 0o755)
        let daemon = try await home.daemon()
        let mode = (try FileManager.default.attributesOfItem(atPath: home.paths.remoteRoot.path))[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o700)
        if enabled {
            try await daemon.start()
            #expect(await daemon.remoteStatus.failure == nil)
            #expect(FileManager.default.fileExists(atPath: home.paths.hostKeyFile.path))
        }
        await daemon.stop()
    }

    @Test func unusableHostKeyKeepsTheLocalDaemonAndSaysWhy() async throws {
        let home = try DaemonHome(config: DaemonHome.remoteConfig())
        defer { home.temp.remove() }
        try FileManager.default.createDirectory(at: home.paths.hostKeyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let garbage = Data("not a key".utf8)
        try garbage.write(to: home.paths.hostKeyFile)
        let daemon = try await home.daemon()
        try await daemon.start()
        #expect(await daemon.remoteBoundPorts.isEmpty)
        let client = try await home.local()
        let status = try #require(try await remoteStatus(client))
        #expect(status.enabled)
        #expect(status.listening.isEmpty)
        #expect(status.failure?.contains("host.key") == true)
        // Never replaced: a new key would unpair every device.
        #expect(try Data(contentsOf: home.paths.hostKeyFile) == garbage)
        await client.close()
        await daemon.stop()
    }

    /// #780: a daemon told to bind any port (`RemoteAnyPortSwitch`) never binds the configured one, here a port
    /// something else holds, and still reports it as the configured port.
    @Test func anyPortBindsAnotherPortThanTheConfiguredOneAndStatusKeepsIt() async throws {
        let blocker = WebSocketListener(host: "127.0.0.1", port: 0)
        let taken = try await blocker.start()
        defer { blocker.stop() }
        let home = try DaemonHome(config: DaemonHome.remoteConfig(port: taken))
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let port = try #require(await daemon.remoteBoundPorts.first)
        #expect(port != taken && port != 0)
        let status = await daemon.remoteStatus
        #expect(status.port == taken)
        #expect(status.listening == ["127.0.0.1:\(port)"])
        #expect(status.failure == nil)
        await daemon.stop()
    }

    /// #780: port 0 in `config.json` is not "any port": the daemon's configured port is the default one (remote access
    /// is off here, so nothing binds it).
    @Test func aConfiguredPortZeroIsTheDefaultPort() async throws {
        let home = try DaemonHome(config: #"{"remote": {"enabled": false, "bind": ["127.0.0.1"], "port": 0}}"#)
        defer { home.temp.remove() }
        let daemon = try await home.daemon(anyPort: false)
        try await daemon.start()
        #expect(await daemon.remoteStatus.port == ResolvedRemote.defaultPort)
        await daemon.stop()
    }

    @Test func bindFailureIsReportedAndTheLocalSocketStillServes() async throws {
        let blocker = WebSocketListener(host: "127.0.0.1", port: 0)
        let taken = try await blocker.start()
        defer { blocker.stop() }
        let home = try DaemonHome(config: DaemonHome.remoteConfig(port: taken))
        defer { home.temp.remove() }
        let daemon = try await home.daemon(anyPort: false)
        try await daemon.start()
        #expect(await daemon.remoteBoundPorts.isEmpty)
        let client = try await home.local()
        let status = try #require(try await remoteStatus(client))
        #expect(status.enabled)
        #expect(status.listening.isEmpty)
        #expect(status.failure?.contains("127.0.0.1:\(taken)") == true)
        guard case .devices = try await client.request(.deviceList) else {
            Issue.record("expected the local socket to serve"); await client.close(); await daemon.stop(); return
        }
        await client.close()
        await daemon.stop()
    }

    /// config.json -> Daemon -> an unknown device pairs, approved by a local client -> the device's hello is welcomed.
    /// A restarted daemon knows the device (its database row) and presents the same host key.
    @Test func remoteDevicePairsAndIsKnownAfterARestart() async throws {
        let home = try DaemonHome(config: DaemonHome.remoteConfig())
        defer { home.temp.remove() }
        let key = Curve25519.KeyAgreement.PrivateKey()

        let daemon = try await home.daemon()
        try await daemon.start()
        let port = try #require(await daemon.remoteBoundPorts.first)
        let client = try await home.local()
        var events = client.events.makeAsyncIterator()
        #expect(try await remoteStatus(client)?.listening == ["127.0.0.1:\(port)"])

        let (remote, secure) = try await dialRemote(port: port, key: key)
        let hostKey = try #require(secure.peerStaticKey?.rawRepresentation)
        #expect(try Data(contentsOf: home.paths.hostKeyFile).count == 32)
        let response = try await remote.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, deviceName: "Phone")))
        guard case .pairing(let info) = response else {
            Issue.record("expected a pairing code, got \(response)"); await client.close(); await daemon.stop(); return
        }
        #expect(info.code == PairingCode.code(handshakeHash: try #require(secure.handshakeHash)))
        #expect(await events.next()?.event == .pairingRequested(info))
        #expect(try await client.request(.pairingApprove(id: info.id)) == .pairing(info))
        #expect(try await remote.event() == .pairingResult(PairingResult(id: info.id, outcome: .approved)))
        try await remote.hello()
        #expect(try await remoteStatus(client)?.connections == 1)

        // Stopping closes the live remote connection and frees the port.
        await client.close()
        await daemon.stop()
        #expect(await remote.closes())
        let probe = WebSocketListener(host: "127.0.0.1", port: port)
        #expect((try? await probe.start()) == port)
        probe.stop()

        let restarted = try await home.daemon()
        try await restarted.start()
        let newPort = try #require(await restarted.remoteBoundPorts.first)
        let (again, secureAgain) = try await dialRemote(port: newPort, key: key)
        #expect(secureAgain.peerStaticKey?.rawRepresentation == hostKey)
        // Known device: welcomed straight away, no pairing.
        try await again.hello()
        let local = try await home.local()
        guard case .devices(let devices) = try await local.request(.deviceList) else {
            Issue.record("expected devices"); await local.close(); await restarted.stop(); return
        }
        #expect(devices.map(\.name) == ["Phone"])
        #expect(devices.first?.publicKey == key.publicKey.rawRepresentation.base64EncodedString())
        await local.close()
        await restarted.stop()
        #expect(await again.closes())
    }

    /// After `Daemon.stop()` nothing remote is left: no task, no connection, the status says stopped and the same port
    /// binds again at once.
    @Test func stopLeavesNoRemoteTasksConnectionsOrPorts() async throws {
        let home = try DaemonHome(config: DaemonHome.remoteConfig())
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        try await daemon.start()
        let port = try #require(await daemon.remoteBoundPorts.first)
        let listener = daemon.remoteListener
        // A live remote connection: a device paired through a local client, welcomed.
        let (remote, _) = try await dialRemote(port: port, key: .init())
        let client = try await home.local()
        let response = try await remote.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, deviceName: "Phone")))
        guard case .pairing(let info) = response else {
            Issue.record("expected a pairing code, got \(response)"); await client.close(); await daemon.stop(); return
        }
        #expect(try await client.request(.pairingApprove(id: info.id)) == .pairing(info))
        #expect(try await remote.event() == .pairingResult(PairingResult(id: info.id, outcome: .approved)))
        try await remote.hello()
        #expect(await daemon.remoteStatus.connections == 1)
        await client.close()

        await daemon.stop()
        #expect(listener.liveTaskCount == 0)
        #expect(await daemon.remoteBoundPorts.isEmpty)
        let hostKey = try HostKeyStore.loadOrCreate(at: home.paths.hostKeyFile).publicKey.rawRepresentation.base64URL
        #expect(await daemon.remoteStatus == RemoteStatus(enabled: true, listening: [], failure: nil, connections: 0, invitationOnly: false, bind: ["127.0.0.1"], port: ResolvedRemote.defaultPort, hostKey: hostKey, networks: []))
        #expect(await remote.closes())
        let probe = WebSocketListener(host: "127.0.0.1", port: port)
        defer { probe.stop() }
        #expect((try? await probe.start()) == port)
    }
}
