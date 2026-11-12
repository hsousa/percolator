import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// #561: the welcome tells a local client the enforcing person gate counts it as unverified, so the app can say why
/// person-only answers fail instead of looping. Never set for the person, a tool, or while the gate is off.
@Suite(.timeLimit(.minutes(1))) struct WelcomeUnverifiedTests {
    typealias Rig = PersonTicketBindingTests.Rig

    private func enforce(_ rig: Rig) async {
        await rig.persons.enforce(approvals: PersonApprovals(publish: { _ in }), paired: { true })
    }

    @Test func aLocalClientWithoutATicketIsToldItIsUnverified() async throws {
        let rig = try await Rig()
        await enforce(rig)
        let (link, _) = try await rig.connect { _ in nil }
        #expect(link.welcome.unverified == true)
        await link.close()
        await rig.stop()
    }

    @Test func thePersonIsNotFlagged() async throws {
        let rig = try await Rig()
        await enforce(rig)
        let me = try #require(PersonPeer.current)
        let (link, id) = try await rig.connect { nonce in rig.tickets.issue(nonce: nonce, from: me) }
        #expect(await rig.persons.isPerson(id))
        #expect(link.welcome.unverified == nil)
        await link.close()
        await rig.stop()
    }

    @Test func aRefusedTicketIsFlagged() async throws {
        let rig = try await Rig()
        await enforce(rig)
        let me = try #require(PersonPeer.current)
        let impostor = PersonPeer(pid: me.pid, pidVersion: me.pidVersion &+ 1)
        let (link, _) = try await rig.connect { nonce in rig.tickets.issue(nonce: nonce, from: impostor) }
        #expect(link.welcome.unverified == true)
        await link.close()
        await rig.stop()
    }

    /// Daemons without a rendezvous (tests, `swift run`, UI-test daemon) keep every client's authority: nothing to say.
    @Test func withTheGateOffNobodyIsFlagged() async throws {
        let rig = try await Rig()
        let (link, _) = try await rig.connect { _ in nil }
        #expect(link.welcome.unverified == nil)
        await link.close()
        await rig.stop()
    }

    /// A person connector told it is unverified (its fetch failed for a passing reason) connects once more with a fresh
    /// ticket; the first connection is closed.
    @Test func thePersonConnectorTriesOnceMoreAndIsThenThePerson() async throws {
        let rig = try await Rig()
        await enforce(rig)
        let me = try #require(PersonPeer.current)
        let asked = PersonTicketBindingTests.Box()
        let (link, id) = try await rig.connect { nonce in
            asked.put(nonce)
            return asked.all.count == 1 ? nil : rig.tickets.issue(nonce: nonce, from: me)
        }
        #expect(asked.all.count == 2)
        #expect(link.welcome.unverified == nil)
        #expect(await rig.persons.isPerson(id))
        await link.close()
        await rig.stop()
    }

    @Test func thePersonConnectorTriesOnlyOnce() async throws {
        let rig = try await Rig()
        await enforce(rig)
        let asked = PersonTicketBindingTests.Box()
        let (link, _) = try await rig.connect { nonce in
            asked.put(nonce)
            return nil
        }
        #expect(asked.all.count == 2)
        #expect(link.welcome.unverified == true)
        await link.close()
        await rig.stop()
    }

    /// No flag (gate off): connected as before, no second attempt.
    @Test func withoutTheFlagTheConnectorDoesNotRetry() async throws {
        let rig = try await Rig()
        let asked = PersonTicketBindingTests.Box()
        let (link, _) = try await rig.connect { nonce in
            asked.put(nonce)
            return nil
        }
        #expect(asked.all.count == 1)
        await link.close()
        await rig.stop()
    }

    @Test func aToolIsNotFlagged() async throws {
        let tokens = ToolTokenRegistry()
        let host = HostID(rawValue: "t")
        let token = await tokens.mint(scope: ToolScope(sessionID: SessionID(host: host, local: "s"), agentID: AgentID(host: host, local: "a")))
        let rig = try await Rig(toolTokens: tokens)
        await enforce(rig)
        let transport = try await FramedConnection.connect(unixPath: rig.socket.path)
        let (client, welcome) = try await DaemonClient.connect(transport: transport, clientKind: .tool, token: token)
        #expect(welcome.unverified == nil)
        await client.close()
        await rig.stop()
    }
}
