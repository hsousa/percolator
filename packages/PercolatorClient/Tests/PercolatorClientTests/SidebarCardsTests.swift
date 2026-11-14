import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// The iOS sessions list's cards (#621): a group's shown members share one card under its header, a top-level project is
/// a card of its own.
@Suite(.timeLimit(.minutes(1))) struct SidebarCardsTests {
    typealias M = SidebarModelTests

    static func describe(_ cards: [SidebarModel.Card]) -> [String] {
        cards.map { card in
            switch card {
            case .group(let header, let members): "[\(header.name)] " + members.map(\.name).joined(separator: ",")
            case .project(let section): section.name
            }
        }
    }

    @Test func membersShareTheirGroupsCardAndTopLevelProjectsStandAlone() {
        let model = M.groupedModel()
        let cards = SidebarModel.cards(model.items)
        #expect(Self.describe(cards) == ["alpha", "[Work] gamma,beta", "[Empty] ", "delta"])
        #expect(cards.map(\.id) == [.project(M.alpha.id), .group(M.work), .group(M.empty), .project(M.delta.id)])
    }

    @Test func aCollapsedGroupIsItsHeaderWithNoMembers() {
        let cards = SidebarModel.cards(M.groupedModel(collapsed: [M.work]).items)
        #expect(Self.describe(cards) == ["alpha", "[Work] ", "[Empty] ", "delta"])
        guard case .group(let header, _) = cards[1] else { Issue.record("no group"); return }
        #expect(header.isCollapsed && header.projectCount == 2)
    }

    @Test func searchResultsGroupTheSameWay() {
        let model = M.groupedModel()
        let narrowed = model.items(matching: "s-gam", branch: { "b-\($0.name)" })
        #expect(Self.describe(SidebarModel.cards(narrowed)) == ["[Work] gamma"])
    }

    @Test func noItemsNoCards() {
        #expect(SidebarModel.cards([]).isEmpty)
    }
}
