import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #728: the sessions clients show, per connection, and their union.
@Suite(.timeLimit(.minutes(1))) struct SessionVisibilityTests {
    static let host = HostID(rawValue: "h")
    static func id(_ local: String) -> SessionID { SessionID(host: host, local: local) }

    @Test func theUnionCoversEveryConnectionAndAClosedOneLeavesIt() {
        let visibility = SessionVisibility()
        let mac = UUID(), phone = UUID()
        visibility.set([Self.id("a"), Self.id("b")], for: mac)
        visibility.set([Self.id("b"), Self.id("c")], for: phone)
        #expect(visibility.union == [Self.id("a"), Self.id("b"), Self.id("c")])
        visibility.drop(mac)
        #expect(visibility.union == [Self.id("b"), Self.id("c")])
        visibility.drop(phone)
        #expect(visibility.union.isEmpty)
    }

    @Test func aNewSetReplacesTheConnectionsLastOne() {
        let visibility = SessionVisibility()
        let mac = UUID()
        visibility.set([Self.id("a")], for: mac)
        visibility.set([Self.id("b")], for: mac)
        #expect(visibility.union == [Self.id("b")])
        visibility.set([], for: mac)
        #expect(visibility.union.isEmpty)
    }

    @Test func aConnectionNamesAtMostItsCap() {
        let visibility = SessionVisibility(maxPerConnection: 2)
        visibility.set([Self.id("a"), Self.id("b"), Self.id("c")], for: UUID())
        #expect(visibility.union == [Self.id("a"), Self.id("b")])
    }

    @Test func updatesStartWithTheCurrentUnionAndFollowOnlyChanges() async {
        let visibility = SessionVisibility()
        let mac = UUID()
        visibility.set([Self.id("a")], for: mac)
        var updates = visibility.updates().makeAsyncIterator()
        #expect(await updates.next() == [Self.id("a")])
        visibility.set([Self.id("a")], for: UUID()) // same union: nothing new
        visibility.set([Self.id("b")], for: mac)
        #expect(await updates.next() == [Self.id("a"), Self.id("b")])
    }
}

/// #728: `session.visible` through the request handler: accepted, kept per connection, dropped when it ends.
@Suite(.timeLimit(.minutes(1))) struct SessionVisibleRequestTests {
    @Test func theRequestSetsTheConnectionsSetAndItsEndDropsIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let visibility = SessionVisibility()
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
            visibility: visibility
        )
        let session = try await f.rootSession()
        let connection = UUID()
        let answer = await handler.handle(.sessionVisible(SessionVisibleParams(sessionIDs: [session.id])), connection: connection)
        #expect(answer == .accepted)
        #expect(visibility.union == [session.id])
        await handler.connectionEnded(connection)
        #expect(visibility.union.isEmpty)
    }

    @Test func aRequestWithoutAConnectionChangesNothing() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let visibility = SessionVisibility()
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
            visibility: visibility
        )
        let answer = await handler.handle(.sessionVisible(SessionVisibleParams(sessionIDs: [SessionVisibilityTests.id("a")])))
        #expect(answer == .accepted)
        #expect(visibility.union.isEmpty)
    }
}
