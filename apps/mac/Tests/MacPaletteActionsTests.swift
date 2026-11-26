import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// The palette rows' Mac actions (#865) that need no daemon: showing a session, Settings panes, host settings, copy.
@MainActor @Suite(.timeLimit(.minutes(1))) struct MacPaletteActionsTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    let app = AppModel()
    let scene = SceneModel()
    let pasteboard = NSPasteboard(name: .init("test-\(UUID())"))

    func actions(opened: @escaping @MainActor () -> Void = {}) -> MacPaletteActions {
        MacPaletteActions(app: app, scene: scene, openSettings: opened, pasteboard: pasteboard)
    }

    @Test func openShowsTheSessionHereOrAsksForANewWindow() {
        var windows = 0
        app.openMainWindow = { windows += 1 }
        let actions = actions()
        actions.open(session: Self.session, on: .local, newWindow: false)
        #expect(scene.selectedSessionID == Self.session)
        #expect(windows == 0)
        actions.open(session: Self.session, on: .local, newWindow: true)
        #expect(windows == 1)
        #expect(app.takeNewWindowSelection() == HostSession(host: .local, session: Self.session))
    }

    /// #866: a project row's New Session… is a page pushed in this palette, never a request for a second palette; with
    /// no connected host there is none to push.
    @Test func newSessionIsAPageInThisPaletteNotASecondPalette() {
        let project = ProjectID(host: HostID(rawValue: "h"), local: "p")
        #expect(actions().newSession(in: project, on: .local) == nil)
        #expect(scene.newSessionRequest == nil)
    }

    @Test func aSettingsRowOpensItsPaneOnTheWindowsHost() {
        var opened = 0
        actions { opened += 1 }.openSettings(pane: "build-queue")
        #expect(app.settingsTab == .buildQueue)
        #expect((app.settingsHost ?? .local) == .local, "nil = This Mac")
        #expect(opened == 1)
    }

    /// A host pane shows the window's host; an app pane (General, Hosts) keeps the remembered Settings host.
    @Test func onlyAHostPaneMovesTheSettingsHostToTheWindows() throws {
        let hosts = HostScopeFixtures.hosts()
        let studio = try hosts.addHost(name: "Studio", url: HostScopeFixtures.url("studio")).ref
        let app = AppModel(options: HostScopeFixtures.options(), hosts: hosts)
        let actions = MacPaletteActions(app: app, scene: scene, openSettings: {}, pasteboard: pasteboard)
        app.settingsHost = studio
        actions.openSettings(pane: "general")
        #expect(app.settingsTab == .general)
        #expect(app.settingsHost == studio)
        actions.openSettings(pane: "agents")
        #expect(app.settingsTab == .agents)
        #expect((app.settingsHost ?? .local) == .local, "the window shows This Mac")
    }

    @Test func anUnknownPaneOpensNothing() {
        var opened = 0
        actions { opened += 1 }.openSettings(pane: "nope")
        #expect(opened == 0)
    }

    @Test func everySettingsTabHasOnePaletteRow() {
        let tabs = SettingsTab.palettePanes.map(\.tab)
        #expect(tabs == SettingsTab.allCases, "in sidebar order, none missing")
    }

    @Test func hostSettingsEditTheHostInSettings() {
        var opened = 0
        actions { opened += 1 }.openHostSettings(.remote("h-1"))
        #expect(app.hostToEdit == .remote("h-1"))
        #expect(app.settingsTab == .hosts)
        #expect(opened == 1)
    }

    /// #871: nothing to jump to for a session the host doesn't list.
    @Test func aHitOfAnUnknownSessionAsksForNothing() {
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let target = TranscriptTarget(position: 3, role: .user, terms: ["x"])
        actions().openTranscript(target, agent: agent, in: Self.session, on: .local)
        #expect(scene.selectedSessionID == nil)
    }

    @Test func copyPutsTheTextOnThePasteboard() {
        actions().copy("fix-login")
        #expect(pasteboard.string(forType: .string) == "fix-login")
    }
}
