import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A remote connection's `simulator.subscribe` is answered from the read loop under its own topic check: refused before
/// `sub session:<id>`, accepted after, and ended by `unsub`.
@Suite(.serialized, .timeLimit(.minutes(1))) struct RemoteSimulatorStateTests {
    static let session = SessionID(host: HostID(rawValue: "t"), local: "s")
    static let other = SessionID(host: HostID(rawValue: "t"), local: "other")

    /// The next envelope that isn't an event (`remote.status`/`devices` may arrive at any time).
    private func nextNonEvent(_ peer: Peer) async -> Envelope? {
        while true {
            let envelope = await peer.next()
            if case .event? = envelope { continue }
            return envelope
        }
    }

    private func run(_ states: HeldSimulatorStates, _ body: (RemoteFixture, Peer) async throws -> Void) async throws {
        let f = try await RemoteFixture(simulatorStates: states)
        do {
            let key = Curve25519.KeyAgreement.PrivateKey()
            try await f.pair(key)
            let (peer, _, _) = try await f.remoteClient(key: key, source: "10.0.0.1")
            try await peer.hello()
            try await body(f, peer)
        } catch {
            await f.finish()
            throw error
        }
        await f.finish()
    }

    @Test func aRemoteSubscribeNeedsTheTopicAndLeavingTheTopicEndsTheStream() async throws {
        let states = HeldSimulatorStates()
        await states.setInitial(SimulatorState(sessionID: Self.session, devices: [], attached: []), for: Self.session)
        try await run(states) { (_: RemoteFixture, peer: Peer) async throws in
            guard case .failure(let refused) = try await peer.request(.simulatorSubscribe(SessionTarget(sessionID: Self.session))) else {
                Issue.record("expected notSubscribed"); return
            }
            #expect(refused.code == .notSubscribed)
            // Another session's topic doesn't help.
            #expect(try await peer.request(.sub(.session(Self.other))) == .accepted)
            guard case .failure(let still) = try await peer.request(.simulatorSubscribe(SessionTarget(sessionID: Self.session))) else {
                Issue.record("expected notSubscribed"); return
            }
            #expect(still.code == .notSubscribed)
            #expect(await states.subscribeCount == 0)

            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            #expect(try await peer.request(.simulatorSubscribe(SessionTarget(sessionID: Self.session))) == .accepted)
            guard case .simulator(let initial)? = await nextNonEvent(peer) else { Issue.record("expected the initial state"); return }
            #expect(initial.sessionID == Self.session)
            #expect(try await peer.request(.unsub(.session(Self.session))) == .accepted)
            #expect(await states.unsubscribed.count == 1)
            // Nothing is pushed after leaving the topic.
            await states.push(SimulatorState(sessionID: Self.session, devices: [], attached: [SimulatorDeviceState(udid: "U", status: .fused)]))
            let probe = try await peer.send(.sub(.session(Self.other)))
            guard case .response(let answered, .accepted)? = await nextNonEvent(peer), answered == probe else {
                Issue.record("expected the next request's answer, not a push"); return
            }
        }
    }

    /// `simulator.unsubscribe` needs no topic (it only stops what this connection holds).
    @Test func aRemoteUnsubscribeIsAnsweredAndEndsTheStream() async throws {
        let states = HeldSimulatorStates()
        try await run(states) { (_: RemoteFixture, peer: Peer) async throws in
            #expect(try await peer.request(.simulatorUnsubscribe(SessionTarget(sessionID: Self.session))) == .accepted)
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            #expect(try await peer.request(.simulatorSubscribe(SessionTarget(sessionID: Self.session))) == .accepted)
            guard case .simulator? = await nextNonEvent(peer) else { Issue.record("expected the initial state"); return }
            #expect(try await peer.request(.simulatorUnsubscribe(SessionTarget(sessionID: Self.session))) == .accepted)
            #expect(await states.unsubscribed.count == 1)
        }
    }
}
