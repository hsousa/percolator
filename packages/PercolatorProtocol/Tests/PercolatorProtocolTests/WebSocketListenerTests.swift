import Foundation
import Network
import Testing
@testable import PercolatorProtocol

/// Everything `stopped` yields until it finishes.
private func yields(of listener: WebSocketListener) async -> Int {
    var count = 0
    for await _ in listener.stopped { count += 1 }
    return count
}

/// Dials with a raw WebSocket `NWConnection` and reports whether it became ready (false: failed or cancelled).
private func rawDial(port: UInt16, headers: [String: String]) async -> (connection: NWConnection, ready: Bool) {
    let url = URL(string: "ws://127.0.0.1:\(port)")!
    let connection = NWConnection(to: .url(url), using: WebSocketTransport.dialParameters(url: url, headers: headers))
    do {
        try await startAndWait(connection)
        return (connection, true)
    } catch {
        return (connection, false)
    }
}

@Suite(.timeLimit(.minutes(2))) struct WebSocketListenerTests {
    @Test(.timeLimit(.minutes(1)))
    func upgradeWithAnOriginHeaderIsRejected() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        defer { listener.stop() }

        let hostile = await rawDial(port: port, headers: ["Origin": "https://evil.example"])
        defer { hostile.connection.cancel() }
        #expect(!hostile.ready)
        #expect(await eventually { listener.rejectedUpgrades == 1 })

        // Any spelling of the header counts.
        let lower = await rawDial(port: port, headers: ["origin": "null"])
        defer { lower.connection.cancel() }
        #expect(await eventually { listener.rejectedUpgrades == 2 })

        // The rejected ones never reached `accepted`: the next accepted transport is the clean dial.
        let clean = try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
        defer { clean.cancel() }
        var accepted = listener.accepted.makeAsyncIterator()
        let server = try #require(await accepted.next())
        defer { server.cancel() }
        server.handshakeCompleted()
        try await clean.send(Frame(kind: .data, payload: Data([3])))
        #expect(try await collect(server, count: 1) == [Frame(kind: .data, payload: Data([3]))])
        #expect(listener.rejectedUpgrades == 2)
    }

    @Test(.timeLimit(.minutes(1)))
    func upgradeWithoutAnOriginHeaderIsAcceptedAndAlreadyStarted() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        defer { listener.stop() }
        let dial = await rawDial(port: port, headers: ["X-Percolator-Test": "1"])
        defer { dial.connection.cancel() }
        #expect(dial.ready)
        var accepted = listener.accepted.makeAsyncIterator()
        let server = try #require(await accepted.next())
        defer { server.cancel() }
        #expect(await finishes { try? await server.start() })
        #expect(server.remoteAddress == "127.0.0.1")
        #expect(listener.rejectedUpgrades == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func connectionThatNeverUpgradesIsCancelledAfterTheTimeout() async throws {
        let clock = ManualClock()
        let listener = WebSocketListener(host: "127.0.0.1", port: 0, upgradeTimeout: .seconds(10), clock: clock)
        let port = try await listener.start()
        defer { listener.stop() }
        let raw = try await dialTCP(port: port)
        defer { raw.cancel() }
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(9))
        #expect(listener.pendingUpgradeCount == 1, "not before the timeout")
        clock.advance(by: .seconds(1))
        #expect(await finishes { await awaitClosed(raw) })
        #expect(listener.pendingUpgradeCount == 0)

        // A real client still gets through afterwards.
        let client = try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
        defer { client.cancel() }
        var accepted = listener.accepted.makeAsyncIterator()
        let server = try #require(await accepted.next())
        server.cancel()
    }

    /// Remote access listens on several addresses with one port (#967): Network.framework refuses the second with
    /// EADDRINUSE (any family, any order) unless the listeners allow local endpoint reuse. The same address twice is
    /// still refused.
    @Test(.timeLimit(.minutes(1)))
    func twoAddressesShareAPortButOneAddressCannotBeTakenTwice() async throws {
        let first = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await first.start()
        defer { first.stop() }
        let second = WebSocketListener(host: "::1", port: port)
        defer { second.stop() }
        #expect(try await second.start() == port)
        let again = WebSocketListener(host: "127.0.0.1", port: port)
        defer { again.stop() }
        await #expect(throws: (any Error).self) { try await again.start() }
    }

    @Test(.timeLimit(.minutes(1)))
    func upgradeTimeoutDefaultsToTenSeconds() {
        #expect(WebSocketListener(host: "127.0.0.1", port: 0).upgradeTimeout == .seconds(10))
    }

    /// Past `maxPendingUpgrades` connections still upgrading, a new one is cancelled at once (not after the timeout).
    @Test(.timeLimit(.minutes(2)))
    func connectionsOverThePendingUpgradeCapAreCancelled() async throws {
        // Loopback is one source: lift the per-source cap so the global one is what's hit.
        // The upgrade timer never fires (a clock nobody advances): a loaded machine dialling slowly can't time the
        // first connections out before the last is in (#1234).
        let listener = WebSocketListener(
            host: "127.0.0.1", port: 0, maxPendingUpgradesPerSource: WebSocketListener.maxPendingUpgrades + 1, clock: ManualClock()
        )
        let port = try await listener.start()
        defer { listener.stop() }
        var raws: [NWConnection] = []
        defer { raws.forEach { $0.cancel() } }
        for _ in 0..<WebSocketListener.maxPendingUpgrades { raws.append(try await dialTCP(port: port)) }
        try #require(await eventually { listener.pendingUpgradeCount == WebSocketListener.maxPendingUpgrades })
        let extra = try await dialTCP(port: port)
        defer { extra.cancel() }
        #expect(await finishes { await awaitClosed(extra) })
    }

    @Test(.timeLimit(.minutes(1)))
    func perSourceCapDefaultsToFour() {
        #expect(WebSocketListener.defaultMaxPendingUpgradesPerSource == 4)
        #expect(WebSocketListener(host: "127.0.0.1", port: 0).maxPendingUpgradesPerSource == 4)
    }

    /// One source can hold only `maxPendingUpgradesPerSource` upgrades open; the next is cancelled at once, and a
    /// freed slot (here the oldest idle connection timing out) admits the next connection from that source.
    @Test(.timeLimit(.minutes(1)))
    func connectionsOverThePerSourceCapAreCancelled() async throws {
        let clock = ManualClock()
        let listener = WebSocketListener(host: "127.0.0.1", port: 0, upgradeTimeout: .seconds(3), maxPendingUpgradesPerSource: 2, clock: clock)
        let port = try await listener.start()
        defer { listener.stop() }
        let first = try await dialTCP(port: port)
        defer { first.cancel() }
        await clock.waitForSleepers(1)
        // Staggered, so `first` times out before `second`.
        clock.advance(by: .milliseconds(1500))
        let second = try await dialTCP(port: port)
        defer { second.cancel() }
        await clock.waitForSleepers(2)
        try #require(listener.pendingUpgradeCount == 2)

        let third = try await dialTCP(port: port)
        defer { third.cancel() }
        #expect(await finishes { await awaitClosed(third) })
        #expect(listener.pendingUpgradeCount == 2)

        // `first` timing out frees its slot: a real client from the same source gets through.
        clock.advance(by: .milliseconds(1500))
        #expect(await finishes { await awaitClosed(first) })
        try #require(await eventually { listener.pendingUpgradeCount == 1 })
        let client = try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
        defer { client.cancel() }
        var accepted = listener.accepted.makeAsyncIterator()
        let server = try #require(await accepted.next())
        server.cancel()
        // An upgraded connection no longer counts: only `second` is still upgrading.
        #expect(listener.pendingUpgradeCount == 1)
    }

    /// Rejected and timed-out upgrades free their per-source slot.
    @Test(.timeLimit(.minutes(1)))
    func rejectedAndTimedOutUpgradesFreeTheirSlot() async throws {
        let clock = ManualClock()
        let listener = WebSocketListener(host: "127.0.0.1", port: 0, upgradeTimeout: .milliseconds(300), maxPendingUpgradesPerSource: 1, clock: clock)
        let port = try await listener.start()
        defer { listener.stop() }
        let hostile = await rawDial(port: port, headers: ["Origin": "https://evil.example"])
        defer { hostile.connection.cancel() }
        #expect(await eventually { listener.rejectedUpgrades == 1 && listener.pendingUpgradeCount == 0 })

        let idle = try await dialTCP(port: port)
        defer { idle.cancel() }
        try #require(await eventually { listener.pendingUpgradeCount == 1 })
        // The hostile dial's timer ended with its upgrade; `idle`'s is the one sleeping.
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(300))
        #expect(await finishes { await awaitClosed(idle) })
        #expect(await eventually { listener.pendingUpgradeCount == 0 })

        let client = try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
        defer { client.cancel() }
        var accepted = listener.accepted.makeAsyncIterator()
        let server = try #require(await accepted.next())
        server.cancel()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopCancelsConnectionsStillUpgrading() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        let raw = try await dialTCP(port: port)
        defer { raw.cancel() }
        try #require(await eventually { listener.pendingUpgradeCount == 1 })
        listener.stop()
        #expect(listener.pendingUpgradeCount == 0)
        #expect(await finishes { await awaitClosed(raw) })
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppedYieldsWhenTheListenerEndsWithoutStop() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        _ = try await listener.start()
        defer { listener.stop() }
        listener.cancelListenerForTesting()
        #expect(await yields(of: listener) == 1)
        var accepted = listener.accepted.makeAsyncIterator()
        #expect(await accepted.next() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func waitingAfterReadyEndsTheListener() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        _ = try await listener.start()
        defer { listener.stop() }
        listener.simulateWaitingForTesting()
        #expect(await yields(of: listener) == 1)
        var accepted = listener.accepted.makeAsyncIterator()
        #expect(await accepted.next() == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func spoofedVerdictHeaderDoesNotBypassTheOriginCheck() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await listener.start()
        defer { listener.stop() }
        let spoof = await rawDial(port: port, headers: ["Origin": "https://evil.example", "X-Percolator-Upgrade": "accepted"])
        defer { spoof.connection.cancel() }
        #expect(!spoof.ready)
        #expect(await eventually { listener.rejectedUpgrades == 1 })

        let clean = try await WebSocketTransport.connect(url: URL(string: "ws://127.0.0.1:\(port)")!)
        defer { clean.cancel() }
        var accepted = listener.accepted.makeAsyncIterator()
        let server = try #require(await accepted.next())
        defer { server.cancel() }
        server.handshakeCompleted()
        try await clean.send(Frame(kind: .data, payload: Data([4])))
        #expect(try await collect(server, count: 1) == [Frame(kind: .data, payload: Data([4]))])
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppedDoesNotYieldOnStop() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        _ = try await listener.start()
        listener.stop()
        #expect(await yields(of: listener) == 0)
        // A later system cancel of the same listener changes nothing.
        listener.cancelListenerForTesting()
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppedDoesNotYieldWhenStartFails() async throws {
        let first = WebSocketListener(host: "127.0.0.1", port: 0)
        let port = try await first.start()
        defer { first.stop() }
        let second = WebSocketListener(host: "127.0.0.1", port: port)
        await #expect(throws: (any Error).self) { _ = try await second.start() }
        #expect(await yields(of: second) == 0)
    }

    /// A `stop()` that lands before the listener is published never leaves a bound port behind.
    @Test(.timeLimit(.minutes(1)))
    func stopBeforeStartBindsNothing() async throws {
        let listener = WebSocketListener(host: "127.0.0.1", port: 0)
        listener.stop()
        await #expect(throws: CancellationError.self) { _ = try await listener.start() }
        #expect(await yields(of: listener) == 0)
    }
}
