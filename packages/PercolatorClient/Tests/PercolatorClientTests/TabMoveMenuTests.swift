import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct TabMoveMenuTests {
    static let terminal = Surface.terminal(TerminalID(host: HostID(rawValue: "h"), local: "1"))
    static let layout = SessionLayout(main: [.unknown(kind: "home", id: nil), .diff], bottom: [terminal], side: [.files])

    @Test func everyOtherRegionInMainBottomSideOrder() {
        #expect(TabMoveMenu.items(surface: .diff, in: Self.layout) == [.bottom, .side])
        #expect(TabMoveMenu.items(surface: Self.terminal, in: Self.layout) == [.main, .side])
        #expect(TabMoveMenu.items(surface: .files, in: Self.layout) == [.main, .bottom])
    }

    /// #893: nothing is pinned; a retired Home tab moves like any other.
    @Test func aRetiredHomeTabMoves() {
        #expect(TabMoveMenu.items(surface: .unknown(kind: "home", id: nil), in: Self.layout) == [.bottom, .side])
    }

    @Test func aTabNotInTheLayoutHasNone() {
        #expect(TabMoveMenu.items(surface: .settings, in: Self.layout).isEmpty)
        let unknown = Surface.unknown(kind: "simulator", id: "sim", extra: [:])
        #expect(TabMoveMenu.items(surface: unknown, in: Self.layout).isEmpty)
    }
}
