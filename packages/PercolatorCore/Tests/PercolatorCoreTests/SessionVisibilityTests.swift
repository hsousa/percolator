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

    static func tab(_ local: String) -> PanelTabID { PanelTabID(host: host, local: local) }

    @Test func panelTabsAreKeptPerConnectionCappedAndFollowedLikeSessions() async {
        let visibility = SessionVisibility(maxPerConnection: 2)
        let mac = UUID(), phone = UUID()
        var updates = visibility.panelTabUpdates().makeAsyncIterator()
        #expect(await updates.next() == [])
        visibility.set([Self.id("a")], panelTabs: [Self.tab("p"), Self.tab("q"), Self.tab("r")], for: mac)
        #expect(await updates.next() == [Self.tab("p"), Self.tab("q")])
        visibility.set([], panelTabs: [Self.tab("x")], for: phone)
        #expect(await updates.next() == [Self.tab("p"), Self.tab("q"), Self.tab("x")])
        // The sessions alone changing yields no panel update; a session-only set clears the connection's tabs.
        visibility.set([Self.id("b")], panelTabs: [Self.tab("p"), Self.tab("q")], for: mac)
        visibility.set([Self.id("b")], for: mac)
        #expect(await updates.next() == [Self.tab("x")])
        visibility.drop(phone)
        #expect(await updates.next() == [])
        #expect(visibility.union == [Self.id("b")])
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
        let tab = SessionVisibilityTests.tab("p")
        let shown = SessionVisibleParams(sessionIDs: [session.id], panelTabIDs: [tab])
        #expect(await handler.handle(.sessionVisible(shown), connection: connection) == .accepted)
        #expect(visibility.panelUnion == [tab])
        await handler.connectionEnded(connection)
        #expect(visibility.union.isEmpty && visibility.panelUnion.isEmpty)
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
