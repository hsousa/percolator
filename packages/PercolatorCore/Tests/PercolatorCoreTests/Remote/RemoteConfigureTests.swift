import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

private struct NoKey: Error {}

/// `remote.configure` and `remote.interfaces`: validated, written to `config.json`, applied live to the service, the
/// gate and the listener; local-only.
@Suite(.timeLimit(.minutes(1))) struct RemoteConfigureTests {
    private func status(_ response: Response) -> RemoteStatus? {
        if case .remoteStatus(let status) = response { status } else { nil }
    }

    private func failure(_ response: Response) -> ProtocolError? {
        if case .failure(let error) = response { error } else { nil }
    }

    // MARK: Enable, disable, rebind

    @Test func enableStartsListeningLiveAndPersists() async throws {
        let f = try await RemoteFixture(enabled: false, listening: nil, port: 0)
        let listener = f.attachListener()
        await listener.start()
        #expect(await listener.boundPorts.isEmpty)
        #expect(f.remote.hostKey == nil)

        let on = try #require(status(await f.configure(RemoteConfigureParams(enabled: true))))
        #expect(on.enabled)
        let port = try #require(await listener.boundPorts.first)
        #expect(on.listening == ["127.0.0.1:\(port)"])
        #expect(on.bind == ["127.0.0.1"])
        #expect(on.port == 0)
        #expect(f.remote.enabled)
        #expect(f.remote.hostKey != nil)
        #expect(FileManager.default.fileExists(atPath: f.hostKeyFile.path))
        #expect(try f.storedRemote()?["enabled"] as? Bool == true)
        let mode = try FileManager.default.attributesOfItem(atPath: f.configFile.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        // The gate serves with the new key: a paired device is welcomed, and an invitation can be made.
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, secure) = try await dialRemote(port: port, key: key)
        #expect(secure.peerStaticKey?.rawRepresentation == f.remote.hostKey?.publicKey.rawRepresentation)
        try await peer.hello()
        let (_, link) = try await f.invite()
        #expect(link.urls == ["ws://127.0.0.1:\(port)"])
        await listener.stop()
        await f.finish()
    }

    @Test func disableClosesRemoteConnectionsCancelsTheInvitationAndKeepsDevices() async throws {
        let f = try await RemoteFixture(listening: nil, port: 0)
        let made = MadeListeners()
        let listener = f.attachListener(made: made)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _) = try await dialRemote(port: port, key: key)
        try await peer.hello()
        let local = try await f.local()
        let (invitation, _) = try await f.invite()
        let devices = await f.devices.all()

        let off = try #require(status(await f.configure(RemoteConfigureParams(enabled: false))))
        #expect(!off.enabled)
        #expect(off.listening.isEmpty)
        #expect(off.invitation == nil)
        #expect(await peer.closes())
        #expect(try await local.event(includingDevices: false) == .invitationResult(InvitationResult(id: invitation.id, outcome: .cancelled)))
        #expect(await f.devices.all() == devices)
        #expect(made.all.map(\.isReleased) == [true])
        #expect(try f.storedRemote()?["enabled"] as? Bool == false)
        // The key stays loaded, but the gate refuses new remote connections.
        #expect(f.remote.hostKey != nil)
        let (client, served) = LoopbackTransport.pair()
        f.server.adopt(served, kind: .remote(source: "10.0.0.9"))
        #expect(await pollUntil { served.cancelCount > 0 })
        // Refused at the gate, before any handshake started.
        #expect(served.startCount == 0)
        _ = client
        #expect(await f.limiter.preAuthCount == 0)
        // Local connections are untouched (the closed remote one no longer counts its device connected).
        #expect(await pollUntil { f.server.connectedDeviceIDs().isEmpty })
        #expect(try await local.request(.deviceList) == .devices(devices.map { $0.live(false) }))
        await listener.stop()
        await f.finish()
    }

    /// A peer still pairing and one mid-handshake are remote connections too: disabling closes both and drops the pending
    /// pairing; paired devices stay.
    @Test func disableClosesPendingAndHandshakingPeersAndDropsThePendingPairing() async throws {
        let f = try await RemoteFixture()
        try await f.pair(Curve25519.KeyAgreement.PrivateKey())
        let devices = await f.devices.all()
        // Unknown key: its hello leaves a pairing pending.
        let (pending, _, _) = try await f.remoteClient(source: "10.0.0.2")
        let hello = Hello(protocolVersion: ProtocolVersion.current, clientKind: .test, transport: nil, deviceName: "Tablet", invitation: nil)
        guard case .pairing(let info) = try await pending.request(.hello(hello)) else {
            Issue.record("expected a pending pairing"); await f.finish(); return
        }
        #expect(await f.remote.status().pendingPairing?.id == info.id)
        // The pending peer holds its pre-auth ticket through pairing.
        #expect(await f.limiter.preAuthCount == 1)
        // Adopted, but the client never sends the first handshake message: a second ticket once it is admitted.
        let (handshaking, served) = LoopbackTransport.pair()
        f.server.adopt(served, kind: .remote(source: "10.0.0.3"))
        #expect(await pollUntil { await f.limiter.preAuthCount == 2 })

        let off = try #require(status(await f.configure(RemoteConfigureParams(enabled: false))))
        #expect(!off.enabled)
        #expect(await pending.closes())
        #expect(await pollUntil { served.cancelCount > 0 })
        _ = handshaking
        #expect(await pollUntil { await f.remote.status().pendingPairing == nil })
        #expect(await pollUntil {
            let (preAuth, adopted) = (await f.limiter.preAuthCount, await f.limiter.adoptedCount)
            return preAuth == 0 && adopted == 0
        })
        #expect(await f.devices.all() == devices)
        await f.finish()
    }

    @Test func changingTheBindWhileEnabledRebindsAndClosesConnections() async throws {
        let f = try await RemoteFixture(listening: nil, bind: ["10.1.1.1"], port: 0)
        let made = MadeListeners.onLoopback()
        let listener = f.attachListener(made: made)
        await listener.start()
        let old = try #require(await listener.boundPorts.first)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _) = try await dialRemote(port: old, key: key)
        try await peer.hello()

        let changed = try #require(status(await f.configure(RemoteConfigureParams(bind: ["10.2.2.2"]))))
        let new = try #require(await listener.boundPorts.first)
        #expect(changed.listening == ["10.2.2.2:\(new)"])
        #expect(changed.bind == ["10.2.2.2"])
        #expect(made.addresses == ["10.1.1.1", "10.2.2.2"])
        #expect(made.all.map(\.isReleased) == [true, false])
        #expect(await peer.closes())
        #expect(try f.storedRemote()?["bind"] as? [String] == ["10.2.2.2"])
        await listener.stop()
        await f.finish()
    }

    /// Adding an address stops nothing on the listener, but remote connections are still closed (they re-dial).
    @Test func addingAnAddressWhileEnabledClosesConnectionsAndKeepsTheOldListener() async throws {
        let f = try await RemoteFixture(listening: nil, bind: ["10.1.1.1"], port: 0)
        let made = MadeListeners.onLoopback()
        let listener = f.attachListener(made: made)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _) = try await dialRemote(port: port, key: key)
        try await peer.hello()
        let local = try await f.local()
        let (invitation, _) = try await f.invite()

        let changed = try #require(status(await f.configure(RemoteConfigureParams(bind: ["10.1.1.1", "10.2.2.2"]))))
        #expect(changed.listening.count == 2)
        #expect(made.count(for: "10.1.1.1") == 1)
        #expect(await listener.boundPorts.first == port)
        #expect(await peer.closes())
        // The invitation named the old set of addresses.
        #expect(try await local.event(includingDevices: false) == .invitationResult(InvitationResult(id: invitation.id, outcome: .cancelled)))
        await listener.stop()
        await f.finish()
    }

    /// A change that doesn't move remote access (here `invitationOnly`) keeps connections, the invitation and the listener.
    @Test func changingOnlyInvitationOnlyKeepsConnections() async throws {
        let f = try await RemoteFixture(listening: nil, port: 0)
        let made = MadeListeners()
        let listener = f.attachListener(made: made)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _) = try await dialRemote(port: port, key: key)
        try await peer.hello()
        let (invitation, _) = try await f.invite()

        let changed = try #require(status(await f.configure(RemoteConfigureParams(invitationOnly: true))))
        #expect(changed.invitationOnly == true)
        #expect(f.remote.invitationOnly)
        #expect(changed.invitation == invitation)
        #expect(made.count == 1)
        guard case .devices = try await peer.request(.deviceList) else { Issue.record("expected the connection to stay"); return }
        await listener.stop()
        await f.finish()
    }

    @Test func changingThePortWhileEnabledRebinds() async throws {
        // Port numbers nothing really binds (`onLoopback`): what the listener asks for is each one's `configuredPort`.
        let f = try await RemoteFixture(listening: nil, port: 4001)
        let made = MadeListeners.onLoopback()
        let listener = f.attachListener(made: made)
        await listener.start()
        let old = try #require(await listener.boundPorts.first)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _) = try await dialRemote(port: old, key: key)
        try await peer.hello()

        let changed = try #require(status(await f.configure(RemoteConfigureParams(port: 4002))))
        #expect(made.all.map(\.configuredPort) == [4001, 4002])
        #expect(made.all.map(\.isReleased) == [true, false])
        let new = try #require(made.all.last?.boundPort)
        #expect(changed.listening == ["127.0.0.1:\(new)"])
        #expect(changed.port == 4002)
        #expect(await listener.boundPorts == [new])
        #expect(await peer.closes())
        #expect(try f.storedRemote()?["port"] as? Int == 4002)
        await listener.stop()
        await f.finish()
    }

    @Test func aBindFailureIsReportedPerAddressAndConfigureStillSucceeds() async throws {
        let f = try await RemoteFixture(listening: nil, bind: ["10.1.1.1"], port: 0)
        let made = MadeListeners.onLoopback { address, _ in address == "192.0.2.1" ? .unbindable : .real }
        let listener = f.attachListener(made: made)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)

        let response = await f.configure(RemoteConfigureParams(bind: ["192.0.2.1", "10.1.1.1"]))
        let changed = try #require(status(response), "configure must succeed, got \(response)")
        #expect(changed.bindFailures?.keys.sorted() == ["192.0.2.1"])
        #expect(changed.failure?.contains("192.0.2.1") == true)
        // The kept address is still listening (not rebound).
        #expect(changed.listening == ["10.1.1.1:\(port)"])
        #expect(made.count(for: "10.1.1.1") == 1)
        // Written all the same: the status shows what failed.
        #expect(try f.storedRemote()?["bind"] as? [String] == ["192.0.2.1", "10.1.1.1"])
        await listener.stop()
        await f.finish()
    }

    @Test func enablingClearsAStartupFailure() async throws {
        let f = try await RemoteFixture(enabled: false, listening: nil, startupFailure: "boom", withHostKey: false)
        #expect(await f.remote.status().failure == "boom")
        let on = try #require(status(await f.configure(RemoteConfigureParams(enabled: true))))
        #expect(on.failure == nil)
        await f.finish()
    }

    // MARK: Refusals leave everything unchanged

    @Test(arguments: [
        RemoteConfigureParams(bind: ["not-an-ip"]),
        RemoteConfigureParams(port: 0),
        RemoteConfigureParams(bind: ["0.0.0.0"]),
        RemoteConfigureParams(enabled: true, bind: []),
    ])
    func invalidParamsChangeNothing(_ params: RemoteConfigureParams) async throws {
        let f = try await RemoteFixture(enabled: false, listening: nil, port: 0)
        let original = Data(#"{"claude": {"settings": {}}}"#.utf8)
        try original.write(to: f.configFile)
        let made = MadeListeners()
        let listener = f.attachListener(made: made)
        await listener.start()
        let before = await f.remote.status()

        let error = try #require(failure(await f.configure(params)))
        #expect(error.code == .invalidRequest)
        #expect(f.configBytes() == original)
        #expect(await f.remote.status() == before)
        #expect(f.remote.current == ResolvedRemote(enabled: false, bind: ["127.0.0.1"], port: 0))
        #expect(made.count == 0)
        await listener.stop()
        await f.finish()
    }

    @Test func unparseableConfigFileIsLeftAloneAndNothingChanges() async throws {
        let f = try await RemoteFixture(enabled: false, listening: nil, port: 0)
        let original = Data("{ this is not json".utf8)
        try original.write(to: f.configFile)
        let made = MadeListeners()
        let listener = f.attachListener(made: made)
        await listener.start()
        let before = await f.remote.status()

        let error = try #require(failure(await f.configure(RemoteConfigureParams(enabled: true))))
        #expect(error.code == .configFileInvalid)
        #expect(error.message.contains("config.json"))
        #expect(f.configBytes() == original)
        #expect(await f.remote.status() == before)
        #expect(!f.remote.enabled)
        #expect(f.remote.hostKey == nil)
        #expect(made.count == 0)
        await listener.stop()
        await f.finish()
    }

    @Test func unrelatedKeysAreKept() async throws {
        let f = try await RemoteFixture(enabled: false, listening: nil)
        let json5 = """
        // a comment
        {"claude": {"settings": {"a": "/x"}}, "mystery": 1, "remote": {"enabled": false, "bind": ["127.0.0.1"], "extra": true}}
        """
        try Data(json5.utf8).write(to: f.configFile)
        #expect(status(await f.configure(RemoteConfigureParams(invitationOnly: true))) != nil)
        let bytes = try #require(f.configBytes())
        #expect(String(bytes: bytes, encoding: .utf8)?.hasPrefix("// a comment\n") == true)
        let object = try #require(try JSONSerialization.jsonObject(with: bytes, options: .json5Allowed) as? [String: Any])
        #expect(((object["claude"] as? [String: Any])?["settings"] as? [String: Any])?["a"] as? String == "/x")
        #expect(object["mystery"] as? Int == 1)
        let remote = try #require(object["remote"] as? [String: Any])
        #expect(remote["extra"] as? Bool == true)
        #expect(remote["invitationOnly"] as? Bool == true)
        #expect(f.remote.invitationOnly)
        await f.finish()
    }

    @Test func hostKeyFailureOnEnableWritesNothing() async throws {
        let f = try await RemoteFixture(enabled: false, listening: nil, makeHostKey: { throw NoKey() })
        let made = MadeListeners()
        let listener = f.attachListener(made: made)
        await listener.start()
        let before = await f.remote.status()

        let error = try #require(failure(await f.configure(RemoteConfigureParams(enabled: true))))
        #expect(error.code == .remoteUnavailable)
        #expect(error.message.hasPrefix("remote access can't start"))
        #expect(f.configBytes() == nil)
        #expect(await f.remote.status() == before)
        #expect(!f.remote.enabled)
        #expect(made.count == 0)
        await listener.stop()
        await f.finish()
    }

    // MARK: Local only

    @Test func remoteCallerMayConfigureAndListInterfaces() async throws {
        let interfaces = [RemoteInterface(name: "en0", address: "192.168.1.5", label: "Wi-Fi (en0)", kind: .wifi)]
        let f = try await RemoteFixture(listInterfaces: { interfaces })
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        #expect(try await remote.request(.remoteInterfaces) == .remoteInterfaces(interfaces))
        let changed = try #require(status(try await remote.request(.remoteConfigure(RemoteConfigureParams(invitationOnly: true)))))
        #expect(changed.invitationOnly == true)
        #expect(f.remote.invitationOnly)
        #expect(f.configBytes() != nil)
        let methods = await f.handler.methods
        #expect(methods.contains("remote.configure") && methods.contains("remote.interfaces"))
        await f.finish()
    }

    @Test func localCallerGetsTheInterfaces() async throws {
        let interfaces = [
            RemoteInterface(name: "en0", address: "192.168.1.5", label: "Wi-Fi (en0)", kind: .wifi),
            RemoteInterface(name: "lo0", address: "127.0.0.1", label: "Loopback (lo0)", kind: .loopback),
        ]
        let f = try await RemoteFixture(listInterfaces: { interfaces })
        let local = try await f.local()
        #expect(try await local.request(.remoteInterfaces) == .remoteInterfaces(interfaces))
        await f.finish()
    }

    @Test func remoteStatusShowsTheConfigurationAndInvitationToRemoteCallers() async throws {
        let f = try await RemoteFixture(bind: ["127.0.0.1", "192.0.2.1"])
        await f.remote.recordListener(
            listening: ["127.0.0.1:7777"], failure: "cannot listen on 192.0.2.1", failures: ["192.0.2.1": "cannot listen on 192.0.2.1"],
            sequence: 2
        )
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (invitation, _) = try await f.invite()
        let local = try await f.local()
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let localStatus = try #require(status(try await local.request(.remoteStatus)))
        let remoteStatus = try #require(status(try await remote.request(.remoteStatus)))
        #expect(localStatus.invitation == invitation)
        #expect(remoteStatus.invitation == invitation)
        #expect(remoteStatus.pendingPairing == nil)
        for status in [localStatus, remoteStatus] {
            #expect(status.bind == ["127.0.0.1", "192.0.2.1"])
            #expect(status.port == 7777)
            #expect(status.bindFailures == ["192.0.2.1": "cannot listen on 192.0.2.1"])
        }
        await f.finish()
    }

    // MARK: Wildcard

    @Test func wildcardBindWithAllInterfacesGivesInvitationRoutes() async throws {
        let f = try await RemoteFixture(enabled: false, listening: nil, bind: [], port: 0, listInterfaces: RemoteFixture.lan("192.168.1.5"))
        let listener = f.attachListener(made: .onLoopback())
        await listener.start()
        let on = try #require(status(await f.configure(RemoteConfigureParams(enabled: true, bind: ["0.0.0.0"], allInterfaces: true))))
        let port = try #require(await listener.boundPorts.first)
        #expect(on.listening == ["0.0.0.0:\(port)"])
        let local = try await f.local()
        guard case .invitation(let invitation) = try await local.request(.invitationCreate) else {
            Issue.record("expected an invitation"); await listener.stop(); await f.finish(); return
        }
        #expect(try PairingLink.parse(invitation.link).urls == ["ws://192.168.1.5:\(port)"])
        await listener.stop()
        await f.finish()
    }

    // MARK: Concurrency

    /// While a configure that moves remote access waits for the listener, the old addresses are still recorded: an
    /// invitation made then would name them and outlive the move. It is refused, and none is open afterwards.
    @Test func invitationCreateIsRefusedWhileAConfigureIsRebinding() async throws {
        let f = try await RemoteFixture()
        let gate = Gate()
        f.remote.onReconfigure { _ in await gate.wait() }
        let moving = Task { await f.configure(RemoteConfigureParams(port: 8888)) }
        #expect(await pollUntil { gate.entered == 1 })

        let error = try #require(failure(await f.remote.handle(.invitationCreate) ?? .accepted))
        #expect(error.code == .remoteUnavailable)
        #expect(error.message == "Remote access is being reconfigured.")
        gate.open()
        #expect(status(await moving.value)?.port == 8888)
        #expect(await f.remote.status().invitation == nil)
        await f.finish()
    }

    /// An invitationOnly-only configure leaves the addresses alone: an invitation made meanwhile is not refused.
    @Test func invitationCreateIsNotRefusedWhileAnInvitationOnlyConfigureRuns() async throws {
        let f = try await RemoteFixture()
        let gate = Gate()
        f.remote.onReconfigure { _ in await gate.wait() }
        let changing = Task { await f.configure(RemoteConfigureParams(invitationOnly: true)) }
        #expect(await pollUntil { gate.entered == 1 })

        let response = await f.remote.handle(.invitationCreate)
        #expect(failure(response ?? .accepted)?.message != "Remote access is being reconfigured.")
        gate.open()
        #expect(status(await changing.value)?.invitationOnly == true)
        await f.finish()
    }

    @Test func configureAfterShutdownIsRefusedAndWritesNothing()async throws {
        let f = try await RemoteFixture(enabled: false, listening: nil, port: 0)
        let original = Data(#"{"claude": {"settings": {}}}"#.utf8)
        try original.write(to: f.configFile)
        await f.remote.shutdown()

        let error = try #require(failure(await f.configure(RemoteConfigureParams(enabled: true))))
        #expect(error.code == .remoteUnavailable)
        #expect(error.message == "The daemon is shutting down.")
        #expect(f.configBytes() == original)
        #expect(!f.remote.enabled)
        #expect(f.remote.hostKey == nil)
        #expect(f.remote.invitations == nil)
        await f.finish()
    }

    /// A configure queued behind another when shutdown lands is refused once it gets its turn.
    @Test func configureQueuedWhenShutdownLandsIsRefused() async throws {
        let f = try await RemoteFixture(enabled: false, listening: nil, port: 0)
        let gate = Gate()
        f.remote.onReconfigure { _ in await gate.wait() }
        let first = Task { await f.configure(RemoteConfigureParams(invitationOnly: true)) }
        #expect(await pollUntil { gate.entered == 1 })
        let second = Task { await f.configure(RemoteConfigureParams(enabled: true)) }
        #expect(await pollUntil { await f.remote.queuedConfigures == 1 })
        await f.remote.shutdown()
        let written = f.configBytes()

        gate.open()
        #expect(status(await first.value) != nil)
        let error = try #require(failure(await second.value))
        #expect(error.code == .remoteUnavailable)
        #expect(error.message == "The daemon is shutting down.")
        #expect(f.configBytes() == written)
        #expect(!f.remote.enabled)
        #expect(f.remote.hostKey == nil)
        #expect(f.remote.invitations == nil)
        await f.finish()
    }

    /// Overlapping configure calls are applied one at a time: the file, the service and the listener end up agreeing.
    @Test func concurrentConfiguresEndConsistent() async throws {
        let f = try await RemoteFixture(listening: nil, bind: ["10.0.0.1"], port: 0)
        let made = MadeListeners.onLoopback()
        let listener = f.attachListener(made: made)
        await listener.start()
        let rounds: [(RemoteConfigureParams, RemoteConfigureParams)] = [
            (RemoteConfigureParams(bind: ["10.0.0.2"]), RemoteConfigureParams(bind: ["10.0.0.3", "10.0.0.4"])),
            (RemoteConfigureParams(enabled: false), RemoteConfigureParams(enabled: true, bind: ["10.0.0.5"])),
            (RemoteConfigureParams(enabled: true, bind: ["10.0.0.6"]), RemoteConfigureParams(enabled: false)),
            (RemoteConfigureParams(enabled: true, bind: ["10.0.0.7"]), RemoteConfigureParams(bind: ["10.0.0.8"])),
        ]
        for (first, second) in rounds {
            async let a = f.configure(first)
            async let b = f.configure(second)
            let (ra, rb) = await (a, b)
            #expect(status(ra) != nil && status(rb) != nil)
            let current = f.remote.current
            let stored = try #require(try f.storedRemote())
            #expect(stored["enabled"] as? Bool == current.enabled)
            #expect(stored["bind"] as? [String] == current.bind)
            #expect(f.remote.enabled == current.enabled)
            let listening = await listener.status.listening.map { String($0[..<$0.lastIndex(of: ":")!]) }
            #expect(listening == (current.enabled ? current.bind : []))
            #expect(await listener.boundPorts.count == (current.enabled ? current.bind.count : 0))
        }
        await listener.stop()
        #expect(listener.liveTaskCount == 0)
        await f.finish()
    }
}
