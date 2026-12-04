import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct RemoteGateTests {
    private let project = Project(id: ProjectID(host: HostID(rawValue: "t"), local: "p"), name: "p", path: "/p", isGitRepository: false)

    /// A pending remote client: handshaken and answered with `pairing`.
    private func pending(_ f: RemoteFixture, key: Curve25519.KeyAgreement.PrivateKey = .init(), name: String? = "iPad", source: String = "10.0.0.1")
        async throws -> (Peer, SecureTransport, PairingInfo) {
        let (peer, secure, _) = try await f.remoteClient(key: key, source: source)
        let response = try await peer.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, transport: "remote", deviceName: name)))
        guard case .pairing(let info) = response else { throw PeerError.unexpected("\(response)") }
        return (peer, secure, info)
    }

    // MARK: Paired devices

    @Test func pairedDeviceSaysHelloAndIsTouched() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key)
        #expect(device.lastSeen == nil)
        let (peer, _, _) = try await f.remoteClient(key: key)
        // What the client claims about its transport and name is not what the handler sees.
        try await peer.hello(transport: "local", deviceName: "Spoofed")
        let hello = try #require(await f.handler.hellos.last)
        #expect(hello.transport == "remote")
        #expect(hello.deviceName == nil)
        #expect(await f.devices.all().first?.lastSeen != nil)
        #expect(await f.limiter.adoptedCount == 1)
        #expect(await f.limiter.preAuthCount == 0)
        // Full authority: an ordinary request reaches the handler.
        #expect(try await peer.request(.accountList) == .accepted)
        #expect(await f.handler.methods.contains("account.list"))
        await f.finish()
    }

    @Test func pairedDeviceHelloWithTheWrongVersionGetsVersionsOnly() async throws {
        let m = try await ManagerFixture.make()
        defer { m.temp.remove() }
        let handler = RequestHandler(manager: m.manager, store: m.store, agents: m.agents, terminals: m.terminals, hostID: ManagerFixture.host, gate: .test)
        let f = try await RemoteFixture(serverHandler: handler)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        // It claims to be local: the server stamps the hello remote before the handler sees it.
        let hello = Hello(protocolVersion: 999, clientKind: .ios, transport: "local")
        guard case .failure(let error) = try await peer.request(.hello(hello)) else {
            Issue.record("expected versionMismatch")
            return
        }
        #expect(error.code == .versionMismatch)
        #expect(error.mismatch == VersionMismatch(daemonVersion: "test", protocolVersion: ProtocolVersion.current, minimumPeer: ProtocolVersion.minimumPeer))
        await f.finish()
    }

    @Test func localHelloIsStampedLocalWhateverItClaims() async throws {
        let f = try await RemoteFixture()
        let (client, served) = LoopbackTransport.pair()
        f.server.adopt(served)
        try await Peer(client).hello(transport: "remote", deviceName: "x")
        let hello = try #require(await f.handler.hellos.last)
        #expect(hello.transport == "local")
        #expect(hello.deviceName == nil)
        await f.finish()
    }

    @Test func remoteConnectionsSeePairingAndDeviceEvents() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let local = try await f.local()
        let info = PairingInfo(id: "x", code: "123456", expiresAt: Date(timeIntervalSince1970: 1_800_000_000))
        let expected: [Event] = [
            .pairingRequested(info), .pairingResult(PairingResult(id: "x", outcome: .denied)), .devicesUpdated([]), .projectUpserted(project),
        ]
        for event in expected { await f.store.publishNotice(event) }
        // Remote and local connections both get all of them, in order.
        for event in expected { #expect(try await remote.event() == event) }
        for event in expected { #expect(try await local.event() == event) }
        await f.finish()
    }

    @Test func remoteConnectionsNeverSeeTheStoppingNotice() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        await f.store.publishNotice(.daemonStopping(DaemonStopping(restart: false)))
        await f.store.publishNotice(.projectUpserted(project))
        #expect(try await remote.event() == .projectUpserted(project))
        await f.finish()
    }

    @Test func remoteCallerCanApproveAndEveryoneHearsTheResult() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let local = try await f.local()
        let (other, _, info) = try await pending(f, key: Curve25519.KeyAgreement.PrivateKey(), source: "10.0.0.2")
        #expect(try await remote.event() == .pairingRequested(info))
        #expect(try await local.event() == .pairingRequested(info))
        #expect(try await remote.request(.pairingApprove(id: info.id)) == .pairing(info))
        #expect(try await other.event() == .pairingResult(PairingResult(id: info.id, outcome: .approved)))
        #expect(await f.remote.pairing.pending == nil)
        #expect(await f.devices.all().count == 2)
        // Both subscribers hear the result (their order against the new device list is not fixed).
        for peer in [remote, local] {
            var seen: [Event] = []
            while !(seen.contains { $0.name == "pairing.result" } && seen.contains { $0.name == "devices" }) {
                seen.append(try await peer.event())
            }
            #expect(seen.contains(.pairingResult(PairingResult(id: info.id, outcome: .approved))))
        }
        await f.finish()
    }

    @Test func remoteCallerCanDeny() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let (other, _, info) = try await pending(f, source: "10.0.0.2")
        #expect(try await remote.event() == .pairingRequested(info))
        #expect(try await remote.request(.pairingDeny(id: info.id)) == .pairing(info))
        #expect(try await other.event() == .pairingResult(PairingResult(id: info.id, outcome: .denied)))
        #expect(await other.closes())
        #expect(await f.devices.all().count == 1)
        await f.finish()
    }

    @Test func remoteStatusShowsThePendingPairingToRemoteConnectionsToo() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (other, _, info) = try await pending(f, source: "10.0.0.2")
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        guard case .remoteStatus(let remoteStatus) = try await remote.request(.remoteStatus) else { Issue.record("expected a status"); return }
        #expect(remoteStatus.pendingPairing == info)
        #expect(remoteStatus.enabled)
        _ = other
        await f.finish()
    }

    // MARK: Pairing

    @Test func unknownDeviceGetsAPairingCodeMatchingBothEnds() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (_, secure, info) = try await pending(f)
        let hash = try #require(secure.handshakeHash)
        #expect(info.code == PairingCode.code(handshakeHash: hash))
        #expect(info.code.count == 6 && info.code.allSatisfy(\.isNumber))
        #expect(info.deviceName == "iPad")
        #expect(try await local.event() == .pairingRequested(info))
        // The handler never saw the pending connection.
        #expect(await f.handler.hellos.count == 1)
        await f.finish()
    }

    @Test func approveSendsTheResultAndTheDeviceSaysHelloAgain() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let (remote, _, info) = try await pending(f, key: key)
        #expect(try await local.event() == .pairingRequested(info))

        #expect(try await local.request(.pairingApprove(id: info.id)) == .pairing(info))
        #expect(try await remote.event() == .pairingResult(PairingResult(id: info.id, outcome: .approved)))
        try await remote.hello()
        #expect(await f.handler.hellos.last?.transport == "remote")
        #expect(await f.limiter.adoptedCount == 1)

        // Persisted.
        let reloaded = DeviceStore(database: try testDatabase(in: f.temp.url))
        await reloaded.load()
        let device = try #require(await reloaded.device(forKey: key.publicKey.rawRepresentation))
        #expect(device.name == "iPad")
        // Local clients hear the result and the new list. Their order is not fixed (the result is a queued notice), and
        // the list can come twice (approval, then `connected` after the hello) before the result (#797).
        var sawResult = false, sawDevices = false
        while !(sawResult && sawDevices) {
            let event = try await local.event()
            switch event {
            case .devicesUpdated(let list):
                #expect(list.map(\.id) == [device.id])
                sawDevices = true
            case .pairingResult(let result):
                #expect(result == PairingResult(id: info.id, outcome: .approved))
                sawResult = true
            default:
                Issue.record("unexpected event \(event)")
                return
            }
        }
        await f.finish()
    }

    @Test func denyClosesThePendingConnection() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (remote, _, info) = try await pending(f)
        #expect(try await local.event() == .pairingRequested(info))
        #expect(try await local.request(.pairingDeny(id: info.id)) == .pairing(info))
        #expect(try await remote.event() == .pairingResult(PairingResult(id: info.id, outcome: .denied)))
        #expect(await remote.closes())
        #expect(await f.devices.all().isEmpty)
        #expect(await pollUntil { f.server.connectionCount == 1 })
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        #expect(await f.handler.ended.count == 0)
        await f.finish()
    }

    /// #524: after a Deny the same source (its /64) is refused with `pairingPaused` and closed, without a prompt;
    /// another source still raises one.
    @Test func aDeniedSourceReconnectingIsPausedAndClosed() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (remote, _, info) = try await pending(f, source: "2001:db8:1:2::5")
        #expect(try await local.event() == .pairingRequested(info))
        #expect(try await local.request(.pairingDeny(id: info.id)) == .pairing(info))
        #expect(try await local.event() == .pairingResult(PairingResult(id: info.id, outcome: .denied)))
        #expect(try await remote.event() == .pairingResult(PairingResult(id: info.id, outcome: .denied)))
        #expect(await remote.closes())

        let (again, _, _) = try await f.remoteClient(source: "2001:db8:1:2::77")
        guard case .failure(let error) = try await again.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios))) else {
            Issue.record("expected pairingPaused")
            return
        }
        #expect(error.code == .pairingPaused)
        #expect(await again.closes())
        #expect(await f.remote.pairing.pending == nil)

        let (_, _, other) = try await pending(f, source: "2001:db8:9:9::5")
        #expect(try await local.event() == .pairingRequested(other))
        await f.finish()
    }

    @Test func timeoutClosesThePendingConnectionAndLocalSeesItExpire() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (remote, _, info) = try await pending(f)
        #expect(try await local.event() == .pairingRequested(info))
        await f.clock.waitForSleepers()
        f.clock.advance(by: .seconds(120))
        #expect(try await remote.event() == .pairingResult(PairingResult(id: info.id, outcome: .expired)))
        #expect(await remote.closes())
        #expect(try await local.event() == .pairingResult(PairingResult(id: info.id, outcome: .expired)))
        #expect(await f.remote.pairing.pending == nil)
        await f.finish()
    }

    @Test func pendingConnectionGetsNotPairedAndNoEvents() async throws {
        let f = try await RemoteFixture()
        let (remote, _, info) = try await pending(f)
        let agent = AgentID(host: HostID(rawValue: "t"), local: "a")
        for request in [Request.accountList, .agentSubscribe(AgentTarget(agentID: agent)), .deviceList, .pairingApprove(id: info.id)] {
            guard case .failure(let error) = try await remote.requestBeforeAnyEvent(request) else { Issue.record("expected notPaired for \(request.method)"); continue }
            #expect(error.code == .notPaired)
        }
        // Terminal input is ignored.
        try await remote.transport.send(TerminalData(streamID: 1, offset: 0, bytes: Data("x".utf8)).frame())
        await f.store.publishNotice(.projectUpserted(project))
        await f.store.publishNotice(.pairingResult(PairingResult(id: "other", outcome: .denied)))
        // The next thing to arrive is this answer, not an event.
        guard case .failure(let error) = try await remote.requestBeforeAnyEvent(.accountList) else { Issue.record("expected notPaired"); return }
        #expect(error.code == .notPaired)
        // A second hello is answered with the same pairing.
        #expect(try await remote.requestBeforeAnyEvent(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios))) == .pairing(info))
        #expect(await f.handler.methods.isEmpty)
        #expect(await f.remote.pairing.pending?.id == info.id)
        await f.finish()
    }

    @Test func pendingHelloWithTheWrongVersionIsRefusedWithoutPairing() async throws {
        let f = try await RemoteFixture()
        let (remote, _, _) = try await f.remoteClient()
        guard case .failure(let error) = try await remote.request(.hello(Hello(protocolVersion: 999, clientKind: .ios))) else {
            Issue.record("expected versionMismatch")
            return
        }
        #expect(error.code == .versionMismatch)
        // Versions only: an unpaired device never learns what runs.
        #expect(error.mismatch?.protocolVersion == ProtocolVersion.current)
        #expect(error.mismatch?.runningTerminals == nil)
        #expect(error.mismatch?.busyAgents == nil)
        #expect(error.mismatch?.backgroundTasks == nil)
        #expect(await f.remote.pairing.pending == nil)
        await f.finish()
    }

    @Test func pendingHelloIsCheckedAgainstTheServersGate() async throws {
        let next = ProtocolVersion.current + 1
        let f = try await RemoteFixture(gate: VersionGate(daemonVersion: "next", protocolVersion: next))
        let (remote, _, _) = try await f.remoteClient()
        guard case .failure(let error) = try await remote.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios))) else {
            Issue.record("expected versionMismatch")
            return
        }
        #expect(error.code == .versionMismatch)
        #expect(error.mismatch == VersionMismatch(daemonVersion: "next", protocolVersion: next, minimumPeer: next))
        // At the gate's version the hello goes on to pairing.
        guard case .pairing = try await remote.request(.hello(Hello(protocolVersion: next, clientKind: .ios))) else {
            Issue.record("expected pairing")
            return
        }
        await f.finish()
    }

    /// ADR 0036: an older client inside the gate's window goes on to pairing; one below its floor is refused, naming it.
    @Test func pendingHelloInsideTheWindowGoesOnAndBelowItIsRefused() async throws {
        let next = ProtocolVersion.current + 2
        let f = try await RemoteFixture(gate: VersionGate(daemonVersion: "next", protocolVersion: next, minimumPeer: next - 1))
        let (remote, _, _) = try await f.remoteClient()
        let below = Hello(protocolVersion: next - 2, clientKind: .ios, minimumPeer: next - 2)
        guard case .failure(let error) = try await remote.request(.hello(below)) else {
            Issue.record("expected versionMismatch")
            return
        }
        #expect(error.code == .versionMismatch)
        #expect(error.mismatch?.minimumPeer == next - 1)
        #expect(error.mismatch?.window.outdated(against: below.window) == .peer)
        guard case .pairing = try await remote.request(.hello(Hello(protocolVersion: next - 1, clientKind: .ios, minimumPeer: next - 1))) else {
            Issue.record("expected pairing")
            return
        }
        await f.finish()
    }

    /// A method this daemon doesn't know (a newer client's) is `unsupported`, before pairing too; a malformed known one
    /// stays `invalidRequest`.
    @Test func pendingUnknownMethodIsUnsupported() async throws {
        let f = try await RemoteFixture()
        let (remote, _, _) = try await f.remoteClient()
        try await remote.transport.send(Frame(kind: .control, payload: Data(#"{"id":41,"method":"future.thing","params":{},"type":"req"}"#.utf8)))
        guard case .response(41, .failure(let unknown))? = await remote.next() else {
            Issue.record("expected a failure")
            return
        }
        #expect(unknown.code == .unsupported)
        #expect(unknown.message.contains("future.thing"))
        try await remote.transport.send(Frame(kind: .control, payload: Data(#"{"id":42,"method":"project.add","params":{"x":1},"type":"req"}"#.utf8)))
        guard case .response(42, .failure(let malformed))? = await remote.next() else {
            Issue.record("expected a failure")
            return
        }
        #expect(malformed.code == .invalidRequest)
        await f.finish()
    }

    /// A paired device in the window is welcomed, and the welcome states the daemon's floor.
    @Test func pairedDeviceInsideTheWindowIsWelcomedWithTheFloor() async throws {
        let m = try await ManagerFixture.make()
        defer { m.temp.remove() }
        let gate = VersionGate(daemonVersion: "next", protocolVersion: ProtocolVersion.current + 1, minimumPeer: ProtocolVersion.current)
        let handler = RequestHandler(manager: m.manager, store: m.store, agents: m.agents, terminals: m.terminals, hostID: ManagerFixture.host, gate: gate)
        let f = try await RemoteFixture(gate: gate, serverHandler: handler)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _, _) = try await f.remoteClient(key: key)
        let hello = Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, minimumPeer: ProtocolVersion.minimumPeer)
        guard case .welcome(let welcome) = try await peer.request(.hello(hello)) else {
            Issue.record("expected welcome")
            return
        }
        #expect(welcome.protocolVersion == ProtocolVersion.current + 1)
        #expect(welcome.minimumPeer == ProtocolVersion.current)
        await f.finish()
    }

    @Test func secondUnknownDeviceWhileOneIsPendingIsBusyAndClosed() async throws {
        let f = try await RemoteFixture()
        let (_, _, info) = try await pending(f)
        let (second, _, _) = try await f.remoteClient(source: "10.0.0.2")
        guard case .failure(let error) = try await second.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios))) else {
            Issue.record("expected pairingBusy")
            return
        }
        #expect(error.code == .pairingBusy)
        #expect(await second.closes())
        #expect(await f.remote.pairing.pending?.id == info.id)
        await f.finish()
    }

    @Test func droppingThePendingConnectionDropsTheRequest() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (_, secure, info) = try await pending(f)
        #expect(try await local.event() == .pairingRequested(info))
        secure.cancel()
        #expect(try await local.event() == .pairingResult(PairingResult(id: info.id, outcome: .expired)))
        #expect(await f.remote.pairing.pending == nil)
        #expect(await pollUntil { f.server.connectionCount == 1 })
        #expect(await f.handler.ended.isEmpty)
        await f.finish()
    }

    /// An unpaired peer doesn't get the full frame limit: one frame over `maxPendingFrameSize` closes it.
    @Test func oversizedFrameFromAnUnknownDeviceClosesIt() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (remote, _, info) = try await pending(f)
        #expect(try await local.event() == .pairingRequested(info))
        #expect(await f.limiter.preAuthCount == 1)
        try await remote.transport.send(Frame(kind: .data, payload: Data(count: DaemonServer.maxPendingFrameSize + 1)))
        #expect(await remote.closes())
        #expect(try await local.event() == .pairingResult(PairingResult(id: info.id, outcome: .expired)))
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        #expect(await f.remote.pairing.pending == nil)
        await f.finish()
    }

    /// A frame at the limit is still read (and ignored like any data frame while pending).
    @Test func frameAtThePendingLimitKeepsTheConnection() async throws {
        let f = try await RemoteFixture()
        let (remote, _, info) = try await pending(f)
        try await remote.transport.send(Frame(kind: .data, payload: Data(count: DaemonServer.maxPendingFrameSize)))
        #expect(try await remote.requestBeforeAnyEvent(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios))) == .pairing(info))
        await f.finish()
    }

    /// #525: a pending peer that stops reading can't stall the gate (and hold its pairing slot and ticket): a gate send
    /// not done within `gateSendTimeout` closes the connection.
    @Test func aPendingPeerThatStopsReadingIsClosedAtTheSendTimeout() async throws {
        let sends = ManualClock()
        let f = try await RemoteFixture(sendClock: sends)
        let local = try await f.local()
        let (remote, _, served) = try await f.remoteClient()
        guard case .pairing(let info) = try await remote.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, deviceName: "iPad"))) else {
            Issue.record("expected pairing"); return
        }
        #expect(try await local.event() == .pairingRequested(info))
        served.holdSends()
        _ = try await remote.send(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios)))
        await sends.waitForSleepers()
        // The timeout's sleeper can register before the transport holds the send.
        #expect(await pollUntil { served.heldSendCount == 1 })
        sends.advance(by: f.remote.gateSendTimeout)
        #expect(await remote.closes())
        #expect(try await local.event() == .pairingResult(PairingResult(id: info.id, outcome: .expired)))
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        #expect(await f.remote.pairing.pending == nil)
        await f.finish()
    }

    /// #525: the pairing's outcome is a gate send too: a peer not reading it is closed at the send timeout.
    @Test func aStalledOutcomeSendClosesTheConnectionAtTheSendTimeout() async throws {
        let sends = ManualClock()
        let f = try await RemoteFixture(sendClock: sends)
        let local = try await f.local()
        let (remote, _, served) = try await f.remoteClient()
        guard case .pairing(let info) = try await remote.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, deviceName: "iPad"))) else {
            Issue.record("expected pairing"); return
        }
        #expect(try await local.event() == .pairingRequested(info))
        served.holdSends()
        _ = try await local.request(.pairingDeny(id: info.id))
        await sends.waitForSleepers()
        #expect(await pollUntil { served.heldSendCount == 1 })
        sends.advance(by: f.remote.gateSendTimeout)
        #expect(await remote.closes())
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        await f.finish()
    }

    @Test func theGateSendTimeoutDefaultsToTenSeconds() async throws {
        let f = try await RemoteFixture()
        #expect(f.remote.gateSendTimeout == .seconds(10))
        await f.finish()
    }

    // MARK: Revocation

    @Test func revokeClosesTheLiveConnectionAndReconnectingIsPendingAgain() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        let device = try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let local = try await f.local()
        #expect(f.server.connectionCount == 2)

        #expect(try await local.request(.deviceRevoke(id: device.id)) == .accepted)
        #expect(await remote.closes())
        #expect(await pollUntil { f.server.connectionCount == 1 })
        #expect(try await local.event() == .devicesUpdated([]))
        #expect(await pollUntil { await f.limiter.adoptedCount == 0 })

        let (_, _, info) = try await pending(f, key: key)
        #expect(info.code.count == 6)
        await f.finish()
    }

    @Test func revokeWhileTheConnectionIsBeingAdmittedClosesItWithoutAWelcome() async throws {
        // Revoked after the paired-device lookup but before the device is recorded on the connection: revocation's
        // disconnect finds nothing to close, so only the re-check after recording can stop it.
        let f = try await RemoteFixture(beforeAdmission: { remote, deviceID in
            #expect(await remote.handle(.deviceRevoke(id: deviceID)) == .accepted)
        })
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        // The server may close before the send reports back; the close is what's under test (`closes()` below).
        _ = try? await remote.send(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios)))
        #expect(await remote.closes())
        #expect(await f.handler.hellos.isEmpty)
        #expect(await f.devices.all().isEmpty)
        #expect(await pollUntil { f.server.connectionCount == 0 })
        #expect(await pollUntil { await f.limiter.adoptedCount == 0 })
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        await f.finish()
    }

    // MARK: Hello deadlines

    @Test func silentUnknownDeviceIsClosedAtTheHelloDeadline() async throws {
        let f = try await RemoteFixture()
        let (remote, _, _) = try await f.remoteClient()
        #expect(await pollUntil { await f.limiter.preAuthCount == 1 })
        await f.clock.waitForSleepers()
        f.clock.advance(by: .seconds(15))
        #expect(await remote.closes())
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        #expect(await pollUntil { f.server.connectionCount == 0 })
        #expect(await f.remote.pairing.pending == nil)
        await f.finish()
    }

    @Test func unknownDeviceSendingOnlyOtherRequestsIsClosedAtTheHelloDeadline() async throws {
        let f = try await RemoteFixture()
        let (remote, _, _) = try await f.remoteClient()
        await f.clock.waitForSleepers()
        f.clock.advance(by: .seconds(14))
        // Still open just before the deadline; non-hello requests don't extend it.
        for _ in 0..<3 {
            guard case .failure(let error) = try await remote.request(.accountList) else { Issue.record("expected notPaired"); return }
            #expect(error.code == .notPaired)
        }
        f.clock.advance(by: .seconds(1))
        #expect(await remote.closes())
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        #expect(await f.handler.methods.isEmpty)
        await f.finish()
    }

    @Test func approvedDeviceThatNeverSaysHelloAgainIsClosedAfterTheGrace() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let (remote, _, info) = try await pending(f)
        #expect(try await local.event() == .pairingRequested(info))
        #expect(try await local.request(.pairingApprove(id: info.id)) == .pairing(info))
        #expect(try await remote.event() == .pairingResult(PairingResult(id: info.id, outcome: .approved)))
        // The pairing timeout was cancelled with the approval: the only sleeper is the grace.
        await f.clock.waitForSleepers()
        #expect(f.clock.sleeperCount == 1)
        f.clock.advance(by: .seconds(15))
        #expect(await remote.closes())
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        #expect(await f.limiter.adoptedCount == 0)
        #expect(await f.handler.hellos.count == 1)   // the local client's
        await f.finish()
    }

    @Test func pendingPairingIsBoundByThePairingTimeoutNotTheHelloDeadline() async throws {
        let f = try await RemoteFixture()
        let (remote, _, info) = try await pending(f)
        await f.clock.waitForSleepers()
        // Only the pairing timeout is running: the hello deadline was lifted.
        #expect(f.clock.sleeperCount == 1)
        f.clock.advance(by: .seconds(15))
        #expect(await f.remote.pairing.pending?.id == info.id)
        guard case .failure(let error) = try await remote.requestBeforeAnyEvent(.accountList) else { Issue.record("expected notPaired"); return }
        #expect(error.code == .notPaired)
        await f.finish()
    }

    @Test func silentPairedDeviceIsClosedAtTheHelloDeadline() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        #expect(await pollUntil { await f.limiter.adoptedCount == 1 })
        await f.clock.waitForSleepers()
        f.clock.advance(by: .seconds(15))
        #expect(await remote.closes())
        #expect(await pollUntil { await f.limiter.adoptedCount == 0 })
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        #expect(await f.handler.hellos.isEmpty)
        await f.finish()
    }

    @Test func welcomedPairedDeviceOutlivesTheHelloDeadline() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        f.clock.advance(by: .seconds(60))
        #expect(try await remote.request(.accountList) == .accepted)
        #expect(f.clock.sleeperCount == 0)
        await f.finish()
    }

    /// #833: the deadline is lifted before the welcome goes out, so a client acting on it (here: time moving on) can't
    /// race the disarm and lose the connection it was just welcomed on.
    @Test func theHelloDeadlineIsLiftedBeforeTheWelcomeIsSent() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, served) = try await f.remoteClient(key: key)
        await f.clock.waitForSleepers()
        served.holdSends()
        _ = try await remote.send(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios)))
        #expect(await pollUntil { served.heldSendCount == 1 })
        #expect(f.clock.sleeperCount == 0)
        await f.finish()
    }

    @Test func silentConnectionsNoLongerLockOutAPairedDeviceAfterTheDeadline() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        var silent: [Peer] = []
        for index in 0..<16 {
            let (peer, _, _) = try await f.remoteClient(source: "10.0.1.\(index)")
            silent.append(peer)
        }
        #expect(await pollUntil { await f.limiter.preAuthCount == 16 })
        // Locked out while they hold every pre-auth slot.
        let (client, served) = LoopbackTransport.pair()
        f.server.adopt(served, kind: .remote(source: "10.0.0.1"))
        #expect(await Peer(client).closes())
        #expect(served.startCount == 0)

        await f.clock.waitForSleepers(16)
        f.clock.advance(by: .seconds(15))
        for peer in silent { #expect(await peer.closes()) }
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        let (remote, _, _) = try await f.remoteClient(key: key, source: "10.0.0.2")
        try await remote.hello()
        #expect(await f.limiter.adoptedCount == 1)
        await f.finish()
    }

    // MARK: Gate failures and limits

    @Test func handshakeFailureNeverReachesTheHandler() async throws {
        let f = try await RemoteFixture()
        let (client, served) = LoopbackTransport.pair()
        f.server.adopt(served, kind: .remote(source: "10.0.0.1"))
        // A control frame where the first handshake message belongs.
        try await client.send(Envelope.request(id: 1, .hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios))).frame())
        #expect(await Peer(client).closes())
        #expect(await pollUntil { f.server.connectionCount == 0 })
        #expect(await f.limiter.preAuthCount == 0)
        #expect(await f.handler.methods.isEmpty)
        #expect(await f.handler.ended.isEmpty)
        await f.finish()
    }

    @Test func handshakeTimeoutClosesAndReleasesTheSlot() async throws {
        let f = try await RemoteFixture(handshakeTimeout: .milliseconds(100))
        let (client, served) = LoopbackTransport.pair()
        f.server.adopt(served, kind: .remote(source: "10.0.0.1"))
        #expect(await Peer(client).closes())
        #expect(await pollUntil { f.server.connectionCount == 0 })
        #expect(await f.limiter.preAuthCount == 0)
        #expect(await f.handler.ended.isEmpty)
        await f.finish()
    }

    @Test func remoteConnectionWithoutAHostKeyIsRefused() async throws {
        let f = try await RemoteFixture(enabled: false)
        let (client, served) = LoopbackTransport.pair()
        f.server.adopt(served, kind: .remote(source: "10.0.0.1"))
        #expect(await Peer(client).closes())
        #expect(served.startCount == 0)
        #expect(await f.limiter.preAuthCount == 0)
        await f.finish()
    }

    @Test func theSeventeenthUnauthenticatedConnectionIsRefused() async throws {
        let f = try await RemoteFixture()
        var held: [LoopbackTransport] = []
        for index in 0..<16 {
            let (client, served) = LoopbackTransport.pair()
            f.server.adopt(served, kind: .remote(source: "10.0.1.\(index)"))
            held.append(client)
        }
        #expect(await pollUntil { await f.limiter.preAuthCount == 16 })
        let (client, served) = LoopbackTransport.pair()
        f.server.adopt(served, kind: .remote(source: "10.0.2.1"))
        #expect(await Peer(client).closes())
        #expect(served.startCount == 0)
        #expect(await f.limiter.preAuthCount == 16)
        // Local connections are not limited.
        _ = try await f.local()
        _ = held
        await f.finish()
        #expect(await f.limiter.preAuthCount == 0)
    }

    @Test func preAuthConnectionsPerSourceAreCapped() async throws {
        let f = try await RemoteFixture()
        var held: [LoopbackTransport] = []
        for _ in 0..<ConnectionLimiter.defaultMaxPreAuthPerSource {
            let (client, served) = LoopbackTransport.pair()
            f.server.adopt(served, kind: .remote(source: "2001:db8:0:9::1"))
            held.append(client)
        }
        #expect(await pollUntil { await f.limiter.preAuthCount == ConnectionLimiter.defaultMaxPreAuthPerSource })
        // Same /64, other address: still the same source.
        let (client, served) = LoopbackTransport.pair()
        f.server.adopt(served, kind: .remote(source: "2001:db8:0:9::2"))
        #expect(await Peer(client).closes())
        #expect(served.startCount == 0)
        // A paired device from another source still connects while that source holds its cap (#531).
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key, name: "Phone")
        let (device, _, _) = try await f.remoteClient(key: key, source: "10.0.0.10")
        try await device.hello()
        _ = held
        await f.finish()
    }

    @Test func handshakesPerSourceAreRateLimited() async throws {
        // Lift the concurrent per-source cap so only the rate decides.
        let f = try await RemoteFixture(limiter: ConnectionLimiter(maxPreAuthPerSource: 10))
        var held: [LoopbackTransport] = []
        for _ in 0..<10 {
            let (client, served) = LoopbackTransport.pair()
            f.server.adopt(served, kind: .remote(source: "10.0.0.9"))
            held.append(client)
        }
        #expect(await pollUntil { await f.limiter.preAuthCount == 10 })
        let (client, served) = LoopbackTransport.pair()
        f.server.adopt(served, kind: .remote(source: "10.0.0.9"))
        #expect(await Peer(client).closes())
        #expect(served.startCount == 0)
        // Another source still gets in.
        let (other, _, _) = try await f.remoteClient(source: "10.0.0.10")
        _ = other
        _ = held
        await f.finish()
    }

    @Test func pairedDevicePastTheAdoptedCapIsClosed() async throws {
        let f = try await RemoteFixture(limiter: ConnectionLimiter(maxAdopted: 1))
        let first = Curve25519.KeyAgreement.PrivateKey(), second = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(first, name: "A")
        try await f.pair(second, name: "B")
        let (one, _, _) = try await f.remoteClient(key: first)
        try await one.hello()
        let (two, _, _) = try await f.remoteClient(key: second, source: "10.0.0.2")
        #expect(await two.closes())
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        #expect(await f.limiter.adoptedCount == 1)
        #expect(await f.handler.hellos.count == 1)
        await f.finish()
    }

    // MARK: Global unknown-key cap (#523)

    @Test func unknownKeyPastTheGlobalCapIsClosedFromAnySourceButKnownKeysPass() async throws {
        let f = try await RemoteFixture(limiter: ConnectionLimiter(unknownKeysPerMinute: 1))
        let (first, secure, _) = try await pending(f, source: "10.0.0.1")
        secure.cancel()
        _ = first
        #expect(await pollUntil { await f.remote.pairing.pending == nil })
        // Another source, another key: over the global cap, closed right after the handshake, before any frame is read.
        // Wait for that close so the hello always loses the race (#623): its send may fail, the close is what's under test.
        let (second, _, _) = try await f.remoteClient(source: "2001:db8:9::1")
        #expect(await pollUntil { await f.limiter.preAuthCount == 0 })
        _ = try? await second.send(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, transport: "remote", deviceName: "x")))
        #expect(await second.closes())
        #expect(await f.remote.pairing.pending == nil)
        // A paired device is never counted.
        let known = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(known)
        let (peer, _, _) = try await f.remoteClient(key: known, source: "10.0.0.3")
        try await peer.hello()
        await f.finish()
    }

    @Test func invitedHandshakesDoNotCountTowardTheUnknownKeyCap() async throws {
        let f = try await RemoteFixture(limiter: ConnectionLimiter(unknownKeysPerMinute: 1))
        let (_, link) = try await f.invite()
        let (joiner, secure, _) = try await f.remoteClient(invitation: link.token)
        let hash = try #require(secure.handshakeHash)
        let proof = InvitationProof(id: InvitationProofs.id(token: link.token), proof: InvitationProofs.proof(token: link.token, handshakeHash: hash))
        try await joiner.hello(invitation: proof)
        // The one unknown-key handshake the cap allows is still there.
        _ = try await pending(f, source: "10.0.0.2")
        await f.finish()
    }

    @Test func stopWithAPendingPairingLeavesNothingRunning() async throws {
        let f = try await RemoteFixture()
        let (remote, _, _) = try await pending(f)
        await f.server.stop()
        #expect(f.server.connectionCount == 0)
        #expect(await remote.closes())
        #expect(await f.remote.pairing.pending == nil)
        #expect(await f.limiter.preAuthCount == 0)
        await f.finish()
    }
}
