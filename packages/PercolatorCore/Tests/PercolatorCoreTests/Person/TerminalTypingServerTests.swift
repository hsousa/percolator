import CryptoKit
import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Typing provenance (#491) at the server: terminal input carries who the connection is. The person = a paired remote
/// device or a ticket-verified local client; any other local client is `.unverifiedLocal`.
@Suite(.timeLimit(.minutes(1))) struct TerminalTypingServerTests {
    typealias RecordingTerminals = SimulatorLaneRoutingTests.RecordingTerminals
    static let host = HostID(rawValue: "t")
    static let session = SessionID(host: host, local: "s")
    static let terminal = TerminalID(host: host, local: "term")
    static let ticket = String(repeating: "ab", count: PersonTicket.hexLength / 2)

    /// Runs `body` over a fixture whose server has the person verifier and the recording terminals.
    static func run(_ body: (RemoteFixture, RecordingTerminals) async throws -> Void) async throws {
        let terminals = RecordingTerminals()
        let persons = PersonConnections(verifier: PersonConnectionTests.FakeVerifier([ticket]))
        let f = try await RemoteFixture(terminals: terminals, sessions: FakeSessions(terminals: [terminal: session]), persons: persons)
        do { try await body(f, terminals) } catch {
            await f.finish()
            throw error
        }
        await f.finish()
    }

    /// Subscribes `peer` to the terminal and types `text` into it.
    static func type(_ text: String, on peer: Peer) async throws {
        let response = try await peer.request(.terminalSubscribe(TerminalSubscribeParams(terminalID: terminal, streamID: 3)))
        guard case .terminalStream = response else { throw PeerError.unexpected("\(response)") }
        try await peer.transport.send(TerminalData(streamID: 3, offset: 0, bytes: Data(text.utf8)).frame())
    }

    @Test func anUnverifiedLocalClientTypesAsItself() async throws {
        try await Self.run { f, terminals in
            let peer = try await f.local()
            try await Self.type("ls\n", on: peer)
            #expect(await pollUntil { await terminals.typists == [.unverifiedLocal] })
        }
    }

    @Test func aVerifiedLocalClientTypesAsThePerson() async throws {
        try await Self.run { f, terminals in
            let (client, served) = LoopbackTransport.pair()
            f.server.adopt(served)
            let peer = Peer(client)
            let hello = Hello(protocolVersion: ProtocolVersion.current, clientKind: .mac, personTicket: Self.ticket)
            guard case .welcome = try await peer.request(.hello(hello)) else { Issue.record("no welcome"); return }
            try await Self.type("ls\n", on: peer)
            #expect(await pollUntil { await terminals.typists == [.person] })
        }
    }

    @Test func aRefusedTicketTypesAsUnverified() async throws {
        try await Self.run { f, terminals in
            let (client, served) = LoopbackTransport.pair()
            f.server.adopt(served)
            let peer = Peer(client)
            let wrong = String(repeating: "cd", count: PersonTicket.hexLength / 2)
            let hello = Hello(protocolVersion: ProtocolVersion.current, clientKind: .mac, personTicket: wrong)
            guard case .welcome = try await peer.request(.hello(hello)) else { Issue.record("no welcome"); return }
            try await Self.type("ls\n", on: peer)
            #expect(await pollUntil { await terminals.typists == [.unverifiedLocal] })
        }
    }

    @Test func aPairedDeviceTypesAsThePerson() async throws {
        try await Self.run { f, terminals in
            let key = Curve25519.KeyAgreement.PrivateKey()
            try await f.pair(key)
            let (peer, _, _) = try await f.remoteClient(key: key)
            try await peer.hello()
            #expect(try await peer.request(.sub(.session(Self.session))) == .accepted)
            try await Self.type("ls\n", on: peer)
            #expect(await pollUntil { await terminals.typists == [.person] })
        }
    }
}
