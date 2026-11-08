import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct TabMoveMenuTests {
    static let terminal = Surface.terminal(TerminalID(host: HostID(rawValue: "h"), local: "1"))
    static let layout = SessionLayout(main: [.home, .diff], bottom: [terminal], side: [.files])

    @Test func everyOtherRegionInMainBottomSideOrder() {
        #expect(TabMoveMenu.items(surface: .diff, in: Self.layout, isHomeSession: false) == [.bottom, .side])
        #expect(TabMoveMenu.items(surface: Self.terminal, in: Self.layout, isHomeSession: false) == [.main, .side])
        #expect(TabMoveMenu.items(surface: .files, in: Self.layout, isHomeSession: true) == [.main, .bottom])
    }

    @Test func theHomesPinnedHomeTabHasNoneWhileHomeElsewhereMoves() {
        #expect(TabMoveMenu.items(surface: .home, in: Self.layout, isHomeSession: true).isEmpty)
        #expect(TabMoveMenu.items(surface: .home, in: Self.layout, isHomeSession: false) == [.bottom, .side])
    }

    @Test func aTabNotInTheLayoutHasNone() {
        #expect(TabMoveMenu.items(surface: .settings, in: Self.layout, isHomeSession: false).isEmpty)
        let unknown = Surface.unknown(kind: "simulator", id: "sim", extra: [:])
        #expect(TabMoveMenu.items(surface: unknown, in: Self.layout, isHomeSession: false).isEmpty)
    }
}
