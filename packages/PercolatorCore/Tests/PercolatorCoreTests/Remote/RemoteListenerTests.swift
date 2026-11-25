import CryptoKit
import Foundation
import Network
import Synchronization
import Testing
@testable import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct RemoteListenerTests {
    /// What stands in for "the port is free again" (`FakeListener.isReleased`): false while the listener holds its port,
    /// true once it gave it back, with `stopped` finishing only after.
    @Test func aFakeListenerIsReleasedOnlyOnceItsPortIsGivenBack() async throws {
        let made = MadeListeners.onLoopback()
        let fake = try #require(made.make("10.0.0.1", 4242) as? FakeListener)
        #expect(fake.configuredPort == 4242)
        let port = try await fake.start()
        // Really bound on port 0, not the configured number.
        #expect(port != 4242 && port == fake.boundPort)
        #expect(!fake.isReleased)
        fake.stop()
        for await _ in fake.stopped {}
        #expect(fake.isReleased)
        // One that never binds holds nothing.
        let unbindable = try #require(MadeListeners { _, _ in .unbindable }.make("10.0.0.1", 0) as? FakeListener)
        #expect(unbindable.isReleased)
    }

    private func listener(
        _ f: RemoteFixture, bind: [String] = ["127.0.0.1"], port: UInt16 = 0, made: MadeListeners = MadeListeners(),
        backoff: [Duration] = [.milliseconds(20)], bindsAnyPort: Bool = false
    ) -> RemoteListener {
        RemoteListener(
            config: ResolvedRemote(enabled: true, bind: bind, port: port), server: f.server, service: f.remote,
            makeListener: { made.make($0, $1) }, retryBackoff: backoff, bindsAnyPort: bindsAnyPort, listInterfaces: { [] }
        )
    }

    /// #780: Release ignores the variable; a DEBUG daemon binds any port only for exactly `1`.
    @Test func theAnyPortSwitchIsDebugOnlyAndOffUnlessAsked() {
        let name = "PERCOLATOR_REMOTE_ANY_PORT"
        #expect(RemoteAnyPortSwitch.isEnabled(environment: [name: "1"], debug: true))
        #expect(!RemoteAnyPortSwitch.isEnabled(environment: [name: "1"], debug: false))
        #expect(!RemoteAnyPortSwitch.isEnabled(environment: [:], debug: true))
        #expect(!RemoteAnyPortSwitch.isEnabled(environment: [name: "0"], debug: true))
        #expect(!RemoteAnyPortSwitch.isEnabled(environment: [name: "true"], debug: true))
    }

    /// #780: with `bindsAnyPort` every bind asks for port 0, also after a port change; the configured port stays what
    /// `remote.status` reports.
    @Test func bindsAnyPortAsksForPortZeroAndKeepsTheConfiguredPortInStatus() async throws {
        let f = try await RemoteFixture(listening: nil, port: 4242)
        let made = MadeListeners.onLoopback()
        let listener = listener(f, port: 4242, made: made, bindsAnyPort: true)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        #expect(port != 0 && port != 4242)
        #expect(made.all.map(\.configuredPort) == [0])
        let status = await listener.status
        #expect(status.port == 4242)
        #expect(status.listening == ["127.0.0.1:\(port)"])

        await listener.reconfigure(config(["127.0.0.1"], port: 4243))
        #expect(made.all.map(\.configuredPort) == [0, 0])
        let rebound = try #require(await listener.boundPorts.first)
        #expect(await listener.status.listening == ["127.0.0.1:\(rebound)"])
        await listener.stop()
        await f.finish()
    }

    /// A failed bind names the port that was asked for (0), not a configured one nothing tried.
    @Test func aFailedAnyPortBindNamesPortZero() async throws {
        let f = try await RemoteFixture(listening: nil, port: 4242)
        let made = MadeListeners { _, _ in .unbindable }
        let listener = listener(f, port: 4242, made: made, backoff: [.seconds(30)], bindsAnyPort: true)
        await listener.start()
        let failure = try #require(await listener.status.failure)
        #expect(failure.contains("cannot listen on 127.0.0.1:0:"))
        #expect(!failure.contains("4242"))
        await listener.stop()
        await f.finish()
    }

    /// Settings shows the bind failure: the system's words, never `POSIXErrorCode(rawValue: 48)`.
    @Test func aBindFailureReadsAsWords() {
        #expect(RemoteListener.reason(NWError.posix(.EADDRINUSE)) == "address already in use")
        #expect(RemoteListener.reason(NWError.posix(.EADDRNOTAVAIL)) == "can't assign requested address")
        #expect(RemoteListener.reason(POSIXError(.EACCES)) == "permission denied")
        #expect(RemoteListener.reason(CancellationError()).isEmpty == false)
    }

    @Test func withoutBindsAnyPortTheConfiguredPortIsAskedFor() async throws {
        let f = try await RemoteFixture(listening: nil)
        let made = MadeListeners.onLoopback()
        let listener = listener(f, port: 4242, made: made)
        await listener.start()
        #expect(made.all.map(\.configuredPort) == [4242])
        await listener.stop()
        await f.finish()
    }

    @Test func bindsPortZeroAndReportsTheBoundAddress() async throws {
        let f = try await RemoteFixture()
        let listener = listener(f)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        #expect(port != 0)
        let status = await listener.status
        #expect(status == RemoteStatus(enabled: true, listening: ["127.0.0.1:\(port)"], failure: nil, connections: 0, invitationOnly: false, bind: ["127.0.0.1"], port: 7777, hostKey: f.hostKeyText, networks: []))
        // `remote.status` answers the same.
        #expect(await f.remote.handle(.remoteStatus) == .remoteStatus(status))
        await listener.stop()
        await f.finish()
    }

    @Test func invitationCreateAfterStopIsUnavailable() async throws {
        let f = try await RemoteFixture(listening: nil)
        let listener = listener(f)
        await listener.start()
        #expect(await f.remote.handle(.invitationCreate) != nil)
        await listener.stop()
        guard case .failure(let error)? = await f.remote.handle(.invitationCreate) else { Issue.record("expected a failure"); return }
        #expect(error.code == .remoteUnavailable)
        #expect(await f.remote.invitations?.open == nil)
        await f.finish()
    }

    @Test func pairedDeviceIsServedThroughTheListenerAsRemote() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let listener = listener(f)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let (peer, secure) = try await dialRemote(port: port, key: key)
        #expect(secure.peerStaticKey?.rawRepresentation == f.hostKey.publicKey.rawRepresentation)
        try await peer.hello()
        #expect(await f.handler.hellos.last?.transport == "remote")
        #expect(await listener.status.connections == 1)
        await listener.stop()
        await f.finish()
    }

    /// #525: the transport stays capped until the gate admits a known device; past that the full frame limit holds.
    @Test func anAdmittedDeviceGetsTheFullFrameLimitThroughTheListener() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let listener = listener(f)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let (peer, _) = try await dialRemote(port: port, key: key)
        try await peer.hello()
        // The largest terminal input the served loop takes (4x the unadmitted cap), for no stream: read and ignored.
        #expect(TerminalData.maxChunk > 2 * SecureTransport.maxUnadmittedPayloadLength)
        try await peer.transport.send(TerminalData(streamID: 1, offset: 0, bytes: Data(count: TerminalData.maxChunk)).frame())
        #expect(try await peer.request(.accountList) == .accepted)
        await listener.stop()
        await f.finish()
    }

    /// #525: an unknown device's transport is capped below the gate's own check: an oversized frame closes it there.
    @Test func aPendingDevicesOversizedFrameIsClosedAtTheTransport() async throws {
        let f = try await RemoteFixture()
        let local = try await f.local()
        let listener = listener(f)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let (peer, _) = try await dialRemote(port: port)
        guard case .pairing(let info) = try await peer.request(.hello(Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, deviceName: "iPad"))) else {
            Issue.record("expected pairing"); return
        }
        #expect(try await local.event() == .pairingRequested(info))
        try? await peer.transport.send(Frame(kind: .data, payload: Data(count: SecureTransport.maxUnadmittedPayloadLength + 1)))
        #expect(await peer.closes())
        #expect(try await local.event() == .pairingResult(PairingResult(id: info.id, outcome: .expired)))
        await listener.stop()
        await f.finish()
    }

    @Test func duplicateAddressesBindOnce() async throws {
        let f = try await RemoteFixture()
        let made = MadeListeners()
        let listener = listener(f, bind: ["127.0.0.1", "127.0.0.1"], made: made)
        await listener.start()
        #expect(made.count == 1)
        #expect(await listener.status.listening.count == 1)
        await listener.stop()
        await f.finish()
    }

    @Test func portAlreadyTakenIsReportedAndRetriedUntilItFrees() async throws {
        let f = try await RemoteFixture()
        // "Taken" = every bind of the configured port throws until the test frees it. Never a real port another
        // listener released: a parallel `bind(0)` may own that one before the retry (#777). The one real taken port:
        // `RemoteDaemonTests.bindFailureIsReportedAndTheLocalSocketStillServes`.
        let taken = Mutex(true)
        let made = MadeListeners.onLoopback { _, _ in taken.withLock { $0 } ? .unbindable : .real }
        let listener = listener(f, port: 4242, made: made)
        await listener.start()
        let failure = try #require(await listener.status.failure)
        #expect(failure.contains("127.0.0.1:4242"))
        #expect(await listener.status.listening.isEmpty)
        #expect(await listener.boundPorts.isEmpty)
        // Retried with backoff while it stays taken.
        #expect(await pollUntil { made.count >= 3 })
        taken.withLock { $0 = false }
        // Recovery: bound on the same configured port, failure cleared.
        // On the published status: the bound port is set before the service has the new snapshot.
        #expect(await pollUntil {
            let status = await listener.status
            return status.failure == nil && !status.listening.isEmpty
        })
        let bound = try #require(made.all.last)
        #expect(bound.configuredPort == 4242)
        let port = try #require(bound.boundPort)
        #expect(await listener.boundPorts == [port])
        #expect(await listener.status == RemoteStatus(enabled: true, listening: ["127.0.0.1:\(port)"], failure: nil, connections: 0, invitationOnly: false, bind: ["127.0.0.1"], port: 7777, hostKey: f.hostKeyText, networks: []))
        await listener.stop()
        await f.finish()
    }

    @Test func oneBadAddressDoesNotStopTheGoodOne() async throws {
        let f = try await RemoteFixture()
        // The bad address never binds (its listener throws), whatever this Mac's interfaces are.
        let made = MadeListeners { address, _ in address == "192.0.2.1" ? .unbindable : .real }
        let listener = listener(f, bind: ["192.0.2.1", "127.0.0.1"], made: made, backoff: [.seconds(30)])
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let status = await listener.status
        #expect(status.listening == ["127.0.0.1:\(port)"])
        #expect(status.failure?.contains("192.0.2.1") == true)
        // The good address serves.
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _) = try await dialRemote(port: port, key: key)
        try await peer.hello()
        await listener.stop()
        await f.finish()
    }

    @Test(arguments: [false, true])
    func listenerFailureAfterReadyIsReportedThenRebound(viaWaiting: Bool) async throws {
        let f = try await RemoteFixture()
        // The rebind is held on a gate, so the failure is observed before it lands.
        let rebind = Gate()
        let made = MadeListeners { _, index in index == 1 ? .gated(rebind) : .real }
        let listener = listener(f, made: made)
        await listener.start()
        let first = try #require(made.all.first)
        let firstPort = try #require(await listener.boundPorts.first)
        if viaWaiting { first.inner.simulateWaitingForTesting() } else { first.inner.cancelListenerForTesting() }

        #expect(await pollUntil { await listener.status.failure != nil && rebind.entered == 1 })
        let failed = await listener.status
        #expect(failed.listening.isEmpty)
        #expect(failed.failure?.contains("127.0.0.1:\(firstPort)") == true)
        #expect(failed.failure?.contains("stopped unexpectedly") == true)

        rebind.open()
        #expect(await pollUntil {
            let failure = await listener.status.failure
            let ports = await listener.boundPorts
            return failure == nil && !ports.isEmpty
        })
        #expect(made.count == 2)
        let port = try #require(await listener.boundPorts.first)
        #expect(await listener.status.listening == ["127.0.0.1:\(port)"])
        // The rebound listener serves.
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _) = try await dialRemote(port: port, key: key)
        try await peer.hello()
        await listener.stop()
        await f.finish()
    }

    @Test func stopEndsRetries() async throws {
        let f = try await RemoteFixture()
        // Never binds: every attempt throws, as on a port that stays taken.
        let made = MadeListeners { _, _ in .unbindable }
        let listener = listener(f, made: made, backoff: [.milliseconds(10)])
        await listener.start()
        #expect(await pollUntil { made.count >= 2 })
        await listener.stop()
        let after = made.count
        // stop() awaited every task it ran: nothing is left to call makeListener again.
        #expect(listener.liveTaskCount == 0)
        #expect(made.count == after)
        #expect(await listener.status.listening.isEmpty)
        await f.finish()
    }

    @Test func stopDuringAPendingRebindNeverBinds() async throws {
        let f = try await RemoteFixture()
        let made = MadeListeners()
        // A rebind that would only come long after the test's time limit: stop() returning at all shows it cancelled it.
        let listener = listener(f, made: made, backoff: [.seconds(3600)])
        await listener.start()
        try #require(made.all.first).inner.cancelListenerForTesting()
        #expect(await pollUntil { await listener.status.failure != nil })
        await listener.stop()
        #expect(listener.liveTaskCount == 0)
        #expect(made.count == 1)
        #expect(await listener.boundPorts.isEmpty)
        await f.finish()
    }

    @Test func stopClosesLiveRemoteConnectionsAndFreesThePort() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let made = MadeListeners()
        let listener = listener(f, made: made)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let (peer, _) = try await dialRemote(port: port, key: key)
        try await peer.hello()
        let local = try await f.local()

        await listener.stop()
        #expect(await peer.closes())
        #expect(made.all.map(\.isReleased) == [true])
        #expect(await pollUntil { await listener.status == RemoteStatus(enabled: true, listening: [], failure: nil, connections: 0, invitationOnly: false, bind: ["127.0.0.1"], port: 7777, hostKey: f.hostKeyText, networks: []) })
        // Local connections are untouched (the closed remote one no longer counts its device connected).
        #expect(await pollUntil { f.server.connectedDeviceIDs().isEmpty })
        #expect(try await local.request(.deviceList) == .devices(await f.devices.all().map { $0.live(false) }))
        // Final: a later start binds nothing.
        await listener.start()
        #expect(await listener.boundPorts.isEmpty)
        await f.finish()
    }

    @Test func stopCancelsTheOpenInvitation() async throws {
        let f = try await RemoteFixture(listening: nil)
        let listener = listener(f)
        await listener.start()
        let local = try await f.local()
        let (invitation, _) = try await f.invite()
        await listener.stop()
        #expect(try await local.event() == .invitationResult(InvitationResult(id: invitation.id, outcome: .cancelled)))
        #expect(await f.remote.status().invitation == nil)
        await f.finish()
    }

    @Test func secondStartIsHarmless() async throws {
        let f = try await RemoteFixture()
        let made = MadeListeners()
        let listener = listener(f, made: made)
        async let first: Void = listener.start()
        async let second: Void = listener.start()
        _ = await (first, second)
        await listener.start()
        #expect(made.count == 1)
        #expect(await listener.boundPorts.count == 1)
        // One pump and one watcher; no second bind attempt left behind.
        #expect(listener.liveTaskCount == 2)
        await listener.stop()
        #expect(listener.liveTaskCount == 0)
        await f.finish()
    }

    @Test func stopDuringAnInFlightBindStopsItAndFreesThePort() async throws {
        let f = try await RemoteFixture()
        let gate = Gate()
        let made = MadeListeners { _, _ in .gated(gate) }
        let listener = listener(f, made: made)
        let starting = Task { await listener.start() }
        // The listener bound its port and its start() is held.
        #expect(await pollUntil { gate.entered == 1 })
        let held = try #require(made.all.first)
        #expect(held.boundPort != nil && !held.isReleased)

        await listener.stop()
        #expect(listener.liveTaskCount == 0)
        #expect(held.isReleased)
        #expect(await listener.boundPorts.isEmpty)
        #expect(await listener.status == RemoteStatus(enabled: true, listening: [], failure: nil, connections: 0, invitationOnly: false, bind: ["127.0.0.1"], port: 7777, hostKey: f.hostKeyText, networks: []))
        await starting.value
        #expect(made.count == 1)
        await f.finish()
    }

    @Test func goodAddressFailingWhileABadOneRetriesKeepsBothInStatus() async throws {
        let f = try await RemoteFixture()
        let rebind = Gate()
        let made = MadeListeners { address, index in
            if address == "192.0.2.1" { return .unbindable }
            return index == 1 ? .gated(rebind) : .real
        }
        let listener = listener(f, bind: ["192.0.2.1", "127.0.0.1"], made: made, backoff: [.milliseconds(20)])
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        var status = await listener.status
        #expect(status.listening == ["127.0.0.1:\(port)"])
        #expect(status.failure?.contains("192.0.2.1") == true)
        #expect(status.failure?.contains("127.0.0.1") == false)
        #expect(await pollUntil { made.count(for: "192.0.2.1") >= 3 })

        // The good address fails after ready; its rebind is held on the gate.
        try #require(made.all(for: "127.0.0.1").first).inner.cancelListenerForTesting()
        #expect(await pollUntil {
            await listener.status.failure?.contains("stopped unexpectedly") == true && rebind.entered == 1
        })
        status = await listener.status
        #expect(status.listening.isEmpty)
        #expect(status.failure?.contains("127.0.0.1:\(port)") == true)
        #expect(status.failure?.contains("192.0.2.1") == true)

        // Recovery: the good address is listed again, only the bad one is still failing (and still retried).
        rebind.open()
        #expect(await pollUntil { await listener.boundPorts.count == 1 })
        let newPort = try #require(await listener.boundPorts.first)
        let retried = made.count(for: "192.0.2.1")
        #expect(await pollUntil { made.count(for: "192.0.2.1") > retried })
        status = await listener.status
        #expect(status.listening == ["127.0.0.1:\(newPort)"])
        #expect(status.failure?.contains("192.0.2.1") == true)
        #expect(status.failure?.contains("127.0.0.1") == false)
        await listener.stop()
        #expect(listener.liveTaskCount == 0)
        await f.finish()
    }

    @Test func aStaleListenerSnapshotNeverOverwritesANewerOne() async throws {
        let f = try await RemoteFixture()
        await f.remote.recordListener(listening: ["127.0.0.1:2"], failure: nil, sequence: 2)
        // Older, landing late: dropped.
        await f.remote.recordListener(listening: ["127.0.0.1:1"], failure: "old", sequence: 1)
        // Same number: dropped too.
        await f.remote.recordListener(listening: [], failure: "dup", sequence: 2)
        var status = await f.remote.status()
        #expect(status.listening == ["127.0.0.1:2"])
        #expect(status.failure == nil)
        await f.remote.recordListener(listening: [], failure: "new", sequence: 3)
        status = await f.remote.status()
        #expect(status.listening.isEmpty)
        #expect(status.failure == "new")
        await f.finish()
    }

    // MARK: Reconfigure

    private func config(_ bind: [String], port: UInt16 = 0, enabled: Bool = true) -> ResolvedRemote {
        ResolvedRemote(enabled: enabled, bind: bind, port: port)
    }

    @Test func reconfigureAddsAndRemovesAddresses() async throws {
        let f = try await RemoteFixture(listening: nil)
        let made = MadeListeners.onLoopback()
        let listener = listener(f, bind: ["10.0.0.1"], made: made)
        await listener.start()
        #expect(await listener.boundPorts.count == 1)

        await listener.reconfigure(config(["10.0.0.2"]))
        // Returned with the removed address's port free and the new one bound.
        #expect(made.all(for: "10.0.0.1").map(\.isReleased) == [true])
        #expect(made.all(for: "10.0.0.2").map(\.isReleased) == [false])
        let second = try #require(await listener.boundPorts.first)
        #expect(await listener.boundPorts.count == 1)
        #expect(await listener.status.listening == ["10.0.0.2:\(second)"])
        // One pump and one watcher: nothing of the removed address is left running.
        #expect(listener.liveTaskCount == 2)

        // A kept address is not rebound.
        await listener.reconfigure(config(["10.0.0.2", "10.0.0.3"]))
        #expect(made.count(for: "10.0.0.2") == 1)
        #expect(made.count(for: "10.0.0.3") == 1)
        let ports = await listener.boundPorts
        try #require(ports.count == 2)
        #expect(ports.first == second)
        #expect(await listener.status.listening == ["10.0.0.2:\(second)", "10.0.0.3:\(ports[1])"])
        await listener.stop()
        #expect(listener.liveTaskCount == 0)
        await f.finish()
    }

    @Test func reconfigureRemovingAnAddressClosesRemoteConnections() async throws {
        let f = try await RemoteFixture(listening: nil)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let listener = listener(f, bind: ["10.0.0.1"], made: .onLoopback())
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let (peer, _) = try await dialRemote(port: port, key: key)
        try await peer.hello()
        await listener.reconfigure(config(["10.0.0.2"]))
        #expect(await peer.closes())
        await listener.stop()
        await f.finish()
    }

    @Test func portChangeRebindsEveryAddress() async throws {
        let f = try await RemoteFixture(listening: nil)
        // Port numbers nothing really binds (`onLoopback`): what the listener asks for is each one's `configuredPort`.
        let made = MadeListeners.onLoopback()
        let listener = listener(f, port: 4001, made: made)
        await listener.start()
        #expect(await listener.boundPorts.count == 1)

        await listener.reconfigure(config(["127.0.0.1"], port: 4002))
        #expect(made.all.map(\.configuredPort) == [4001, 4002])
        #expect(made.all.map(\.isReleased) == [true, false])
        let new = try #require(made.all.last?.boundPort)
        #expect(await listener.boundPorts == [new])
        #expect(await listener.status.listening == ["127.0.0.1:\(new)"])
        #expect(listener.liveTaskCount == 2)
        await listener.stop()
        await f.finish()
    }

    @Test func reconfigureToDisabledReleasesPortsAndCanBeReenabled() async throws {
        let f = try await RemoteFixture(listening: nil)
        let made = MadeListeners.onLoopback()
        let listener = listener(f, bind: ["10.0.0.1", "10.0.0.2"], made: made)
        await listener.start()
        #expect(await listener.boundPorts.count == 2)
        #expect(made.all.map(\.isReleased) == [false, false])

        await listener.reconfigure(config(["10.0.0.1", "10.0.0.2"], enabled: false))
        #expect(await listener.boundPorts.isEmpty)
        #expect(listener.liveTaskCount == 0)
        #expect(made.all.map(\.isReleased) == [true, true])
        #expect(await listener.status.listening.isEmpty)

        // Not final: enabling again binds.
        await listener.reconfigure(config(["10.0.0.1"]))
        #expect(await listener.boundPorts.count == 1)
        await listener.stop()
        #expect(listener.liveTaskCount == 0)
        await f.finish()
    }

    @Test func stopAfterReconfigureIsStillFinal() async throws {
        let f = try await RemoteFixture(listening: nil)
        let made = MadeListeners.onLoopback()
        let listener = listener(f, bind: ["10.0.0.1"], made: made)
        await listener.start()
        await listener.reconfigure(config(["10.0.0.2"]))
        await listener.stop()
        #expect(listener.liveTaskCount == 0)
        let after = made.count
        await listener.reconfigure(config(["10.0.0.3"]))
        await listener.start()
        #expect(made.count == after)
        #expect(await listener.boundPorts.isEmpty)
        #expect(await listener.status.listening.isEmpty)
        await f.finish()
    }

    @Test func reconfigureBeforeStartBindsTheNewSetOnStart() async throws {
        let f = try await RemoteFixture(listening: nil)
        let made = MadeListeners.onLoopback()
        let listener = listener(f, bind: ["10.0.0.1"], made: made)
        await listener.reconfigure(config(["10.0.0.2"]))
        #expect(made.count == 0)
        await listener.start()
        #expect(made.addresses == ["10.0.0.2"])
        #expect(await listener.boundPorts.count == 1)
        await listener.stop()
        await f.finish()
    }

    @Test func reconfigureDuringAnInFlightBindStopsItAndFreesThePort() async throws {
        let f = try await RemoteFixture(listening: nil)
        let gate = Gate()
        let made = MadeListeners.onLoopback { address, _ in
            address == "10.0.0.1" ? .gated(gate) : .real
        }
        let listener = listener(f, bind: ["10.0.0.1"], made: made)
        let starting = Task { await listener.start() }
        #expect(await pollUntil { gate.entered == 1 })
        let held = try #require(made.all.first)
        #expect(held.boundPort != nil && !held.isReleased)

        await listener.reconfigure(config(["10.0.0.2"]))
        #expect(held.isReleased)
        let port = try #require(await listener.boundPorts.first)
        #expect(await listener.boundPorts.count == 1)
        #expect(await listener.status.listening == ["10.0.0.2:\(port)"])
        #expect(await listener.status.failure == nil)
        await starting.value
        #expect(made.count(for: "10.0.0.1") == 1)
        #expect(listener.liveTaskCount == 2)
        await listener.stop()
        await f.finish()
    }

    @Test func reconfigureDuringAPendingRebindCancelsIt() async throws {
        let f = try await RemoteFixture(listening: nil)
        let made = MadeListeners.onLoopback { address, _ in address == "10.0.0.1" ? .unbindable : .real }
        // A rebind that would only come long after the test's time limit.
        let listener = listener(f, bind: ["10.0.0.1"], made: made, backoff: [.seconds(3600)])
        await listener.start()
        #expect(await listener.status.bindFailures?["10.0.0.1"] != nil)

        await listener.reconfigure(config(["10.0.0.2"]))
        let status = await listener.status
        #expect(status.failure == nil)
        #expect(status.bindFailures == nil)
        #expect(status.listening.count == 1)
        #expect(listener.liveTaskCount == 2)
        await listener.stop()
        #expect(made.count(for: "10.0.0.1") == 1)
        await f.finish()
    }

    @Test func bindFailuresAreReportedPerAddress() async throws {
        let f = try await RemoteFixture(listening: nil)
        let made = MadeListeners.onLoopback { address, _ in address == "192.0.2.1" ? .unbindable : .real }
        let listener = listener(f, bind: ["192.0.2.1", "10.0.0.1"], made: made)
        await listener.start()
        let status = await listener.status
        #expect(status.bindFailures?.keys.sorted() == ["192.0.2.1"])
        #expect(status.bindFailures?["192.0.2.1"]?.contains("192.0.2.1") == true)
        #expect(status.failure == status.bindFailures?["192.0.2.1"])
        await listener.stop()
        await f.finish()
    }
}
