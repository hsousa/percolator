import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #704: the detach question's wording, the menu placement and the store call.
@Suite(.timeLimit(.minutes(1))) struct DetachConfirmationTests {
    private static let alpha = Fixtures.project("alpha")

    private static func session(_ name: String, parent: String? = nil, created: TimeInterval = 0) -> Session {
        var session = Fixtures.session(name, in: alpha, created: created)
        session.parentID = parent.map { SessionID(host: Fixtures.host, local: "s-\($0)") }
        return session
    }

    @Test func theWordingIsTheAgreedQuestion() {
        let confirmation = DetachConfirmation(child: SessionID(host: Fixtures.host, local: "c"), childName: "fix", parentName: "epic")
        #expect(confirmation.title == "Detach “fix” from “epic”?")
        #expect(confirmation.message.hasPrefix("“epic” will no longer be told when this session finishes, gets blocked or needs you,"))
        #expect(confirmation.message.hasSuffix("The session keeps running. This can't be undone."))
        #expect(DetachConfirmation.menuTitle(parent: "epic") == "Detach from “epic”")
    }

    @Test func theMenuPlacesTheChildRightAfterItsParentsRun() throws {
        let sessions = [Self.session("p", created: 1), Self.session("x", created: 2), Self.session("c", parent: "p", created: 3)]
        let layout = SidebarLayout(
            entries: [.project(Self.alpha.id)],
            sessionOrder: [Self.alpha.id: sessions.map(\.id)]
        )
        let model = SidebarModel(projects: [Self.alpha], sessions: sessions, layout: layout)
        let section = model.sections[0]
        let child = try #require(section.rows.first { $0.name == "c" })
        let confirmation = try #require(DetachConfirmation.forMenu(row: child, in: section, layout: layout))
        #expect(confirmation.parentName == "p")
        #expect(confirmation.placement == [.moveSession(Self.alpha.id, child.id, index: 1)])
    }

    @Test func aRowThatIsNotAChildHasNoConfirmation() throws {
        let section = SidebarModel(projects: [Self.alpha], sessions: [Self.session("p")]).sections[0]
        #expect(DetachConfirmation.forMenu(row: section.rows[0], in: section, layout: .empty) == nil)
    }

    @Test func aMenuDetachOfTheLastRunNeedsNoPlacementWhenAlreadyLast() throws {
        let sessions = [Self.session("p", created: 1), Self.session("c", parent: "p", created: 2)]
        let layout = SidebarLayout(entries: [.project(Self.alpha.id)], sessionOrder: [Self.alpha.id: sessions.map(\.id)])
        let section = SidebarModel(projects: [Self.alpha], sessions: sessions, layout: layout).sections[0]
        let confirmation = try #require(DetachConfirmation.forMenu(row: section.rows[1], in: section, layout: layout))
        #expect(confirmation.placement.isEmpty)
    }
}
