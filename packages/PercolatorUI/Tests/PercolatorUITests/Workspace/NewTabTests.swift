import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct NewTabTests {
    typealias W = WorkspacePresentationTests

    /// #1082: a tab opened without a picked area (the palette, key commands) goes where the one rule says.
    @Test func withoutAPickedAreaATabOpensWhereTheRuleSays() {
        let bare = SessionLayout(main: [.agent(W.core)])
        #expect(NewTabKind.diff.openingRegion(in: bare) == bare.openingRegion(for: .diff))
        #expect(NewTabKind.files.openingRegion(in: SessionLayout(main: [.agent(W.core), .files])) == .main, "an open tab stays")
        #expect(NewTabKind.terminal.openingRegion(in: bare) == Surface.terminal(W.zsh).defaultRegion)
    }

    @Test func theDefaultAreaIsSide() {
        #expect(NewTabKind.defaultRegion == .side)
    }

    @Test func diffAndFilesAreDisabledWhileOpenTerminalNever() {
        #expect(!NewTabKind.diff.isAvailable(in: W.full))
        #expect(!NewTabKind.files.isAvailable(in: W.full))
        #expect(NewTabKind.terminal.isAvailable(in: W.full))
        let bare = SessionLayout(main: [.agent(W.core)])
        #expect(NewTabKind.allCases.allSatisfy { $0.isAvailable(in: bare) })
    }

    @Test func diffAndFilesOpenInTheChosenAreaRevealingIt() {
        let bare = SessionLayout(main: [.agent(W.core)])
        #expect(NewTabKind.diff.openOps(in: .side, layout: bare) == [.openTab(.diff, in: .side, at: nil), .setCollapsed(.side, false)])
        #expect(NewTabKind.files.openOps(in: .main, layout: bare) == [.openTab(.files, in: .main, at: nil)])
        #expect(NewTabKind.diff.openOps(in: .side, layout: W.full).isEmpty)
        #expect(NewTabKind.terminal.openOps(in: .side, layout: bare).isEmpty)
    }

    @Test func aNewTerminalMovesOutOfBottomOnlyWhenAnotherAreaWasPicked() {
        let terminal = Surface.terminal(W.zsh)
        let collapsed = SessionLayout(main: [.agent(W.core)], bottomCollapsed: true)
        #expect(NewTabKind.placeTerminalOps(terminal, in: .bottom, layout: collapsed) == [.setCollapsed(.bottom, false)])
        #expect(NewTabKind.placeTerminalOps(terminal, in: .bottom, layout: W.full).isEmpty)
        #expect(NewTabKind.placeTerminalOps(terminal, in: .main, layout: collapsed) == [.moveTab(terminal, to: .main, at: nil)])
        #expect(NewTabKind.placeTerminalOps(terminal, in: .side, layout: collapsed) == [
            .moveTab(terminal, to: .side, at: nil), .setCollapsed(.side, false),
        ])
    }

    @Test func kindsHaveTitlesAndSymbols() {
        #expect(NewTabKind.allCases.map(\.title) == ["Terminal", "Diff", "Files", "Simulator", "Browser"])
        #expect(NewTabKind.diff.symbol == TabPresentation(surface: .diff, session: W.session(layout: nil)).symbol)
        let simulator = Surface.simulator(SimulatorTabID(host: HostID(rawValue: "local")))
        #expect(NewTabKind.simulator.symbol == TabPresentation(surface: simulator, session: W.session(layout: nil)).symbol)
        let browser = Surface.browser(BrowserTabID(host: HostID(rawValue: "local")))
        #expect(NewTabKind.browser.symbol == TabPresentation(surface: browser, session: W.session(layout: nil)).symbol)
    }

    /// #444: a browser tab is the daemon's to make (`browser.open` with no URL): any number, no layout ops, and without
    /// a picked area it goes where the one rule puts a new browser tab (beside its siblings).
    @Test func aBrowserTabIsAlwaysAvailableAndOpensBesideItsSiblings() {
        let bare = SessionLayout(main: [.agent(W.core)])
        let open = Surface.browser(BrowserTabID(host: HostID(rawValue: "local")))
        let withOne = SessionLayout(main: [.agent(W.core)], bottom: [open])
        #expect(NewTabKind.browser.surface == nil)
        #expect(NewTabKind.browser.isAvailable(in: withOne))
        #expect(NewTabKind.browser.openOps(in: .side, layout: bare).isEmpty)
        #expect(NewTabKind.browser.openingRegion(in: bare) == bare.openingRegion(for: open))
        #expect(NewTabKind.browser.openingRegion(in: withOne) == .bottom)
    }

    /// #294: a simulator tab is the daemon's to make (`simulator.openTab`, like a terminal): any number, no layout ops,
    /// and without a picked area it goes where the one rule puts a new simulator tab (beside its siblings).
    @Test func aSimulatorTabIsAlwaysAvailableAndOpensBesideItsSiblings() {
        let bare = SessionLayout(main: [.agent(W.core)])
        let open = Surface.simulator(SimulatorTabID(host: HostID(rawValue: "local")))
        let withOne = SessionLayout(main: [.agent(W.core)], bottom: [open])
        #expect(NewTabKind.simulator.surface == nil)
        #expect(NewTabKind.simulator.isAvailable(in: withOne))
        #expect(NewTabKind.simulator.openOps(in: .side, layout: bare).isEmpty)
        #expect(NewTabKind.simulator.openingRegion(in: bare) == .side)
        #expect(NewTabKind.simulator.openingRegion(in: withOne) == .bottom)
    }

    // MARK: Placeholder

    @Test func thePlaceholderNamesTheTabItsKindAndTheHost() {
        let session = W.session(layout: W.full)
        let agent = SurfacePlaceholder(surface: .agent(W.core), session: session, hostName: "studio")
        #expect(agent.title == "Agent")
        #expect(agent.message == "Agent tabs aren’t on iOS yet. Open this session on studio to use it.")
        let terminal = SurfacePlaceholder(surface: .terminal(W.zsh), session: session, hostName: "studio")
        #expect(terminal.title == "zsh")
        #expect(terminal.message.hasPrefix("Terminal tabs aren’t on iOS yet."))
        #expect(terminal.symbol == "apple.terminal")
        let unknown = SurfacePlaceholder(surface: .unknown(kind: "whiteboard", id: nil), session: session, hostName: "studio")
        #expect(unknown.message.hasPrefix("whiteboard tabs aren’t on iOS yet."))
        let nameless = SurfacePlaceholder(surface: .unknown(kind: "", id: nil), session: session, hostName: "studio")
        #expect(nameless.message.hasPrefix("These tabs aren’t on iOS yet."))
    }
}
