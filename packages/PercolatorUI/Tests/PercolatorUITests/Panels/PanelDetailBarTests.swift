import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Which of a detail's actions its bar shows, and how (#1587).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelDetailBarTests {
    private static func actions(_ list: [String]) throws -> [PanelAction] {
        try PanelPresentationTests.decode([PanelAction].self, "[" + list.joined(separator: ",") + "]")
    }

    private static func action(_ extra: String = "") -> String { #"{"title":"A"\#(extra),"action":{"verb":"refresh"}}"# }
    private static let symbol = #","symbol":"star""#
    private static let primary = #","style":"primary""#
    private static let destructive = #","style":"destructive","symbol":"trash""#

    @Test func thePrimaryKeepsItsTitleTwoIconsFollowAndTheRestFold() throws {
        let actions = try Self.actions([
            Self.action(Self.symbol), Self.action(), Self.action(Self.primary), Self.action(Self.destructive),
            Self.action(Self.symbol), Self.action(Self.symbol)])
        #expect(PanelDetailBar.layout(actions, width: 800) == PanelDetailBar(titled: 2, icons: [0, 4], menu: [1, 3, 5]))
    }

    @Test func withoutAPrimaryTheFirstSafeActionKeepsItsTitle() throws {
        let actions = try Self.actions([Self.action(Self.destructive), Self.action(), Self.action(Self.symbol)])
        #expect(PanelDetailBar.layout(actions, width: 800) == PanelDetailBar(titled: 1, icons: [2], menu: [0]))
        let only = try Self.actions([Self.action(Self.destructive)])
        #expect(PanelDetailBar.layout(only, width: 800) == PanelDetailBar(titled: nil, icons: [], menu: [0]))
        #expect(PanelDetailBar.layout([], width: 800) == PanelDetailBar(titled: nil, icons: [], menu: []))
    }

    @Test func aNarrowDetailFoldsIcons() throws {
        let actions = try Self.actions(Array(repeating: Self.action(Self.symbol), count: 4))
        #expect(PanelDetailBar.layout(actions, width: 400) == PanelDetailBar(titled: 0, icons: [1], menu: [2, 3]))
        #expect(PanelDetailBar.layout(actions, width: 300) == PanelDetailBar(titled: 0, icons: [], menu: [1, 2, 3]))
    }

    @Test func theTitledActionTakesWhatTheOthersLeave() {
        #expect(PanelDetailBar.titledWidth(width: 400, others: 84, spacing: 40) == 276)
        #expect(PanelDetailBar.titledWidth(width: 120, others: 84, spacing: 40) == 72)
    }

    @Test func theTitleSharesTheBarsLineOnlyWithRoomToRead() {
        #expect(PanelDetailBar.sharesLine(width: 600, bar: 250))
        #expect(!PanelDetailBar.sharesLine(width: 400, bar: 250))
        #expect(PanelDetailBar.sharesLine(width: 300, bar: 40))
    }
}
