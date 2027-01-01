import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1082: plugins drop the actions the host can't perform (`PaletteActions.capabilities`), never a no-op row.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteCapabilitiesTests {
    typealias F = PaletteFixtures
    let source = FakePaletteSource()
    let actions = FakePaletteActions()

    init() {
        source.projects[.local] = [F.project("p", name: "App")]
        source.sessions[.local] = [
            F.session("s1", name: "Fix login", project: "p", workspace: .worktree(path: "/wt/s1", branch: "fix-login", baseRef: "main", owned: true)),
        ]
    }

    func session(_ capabilities: PaletteCapabilities) throws -> PaletteItem {
        actions.capabilities = capabilities
        return try #require(SessionsPalettePlugin(source: source, actions: actions).items(in: F.context()).first)
    }

    @Test func everythingHoldsEachCapability() {
        #expect(PaletteCapabilities.all.contains([.newWindow, .revealInFinder, .newSession, .renameSession, .addProject, .agents]))
    }

    @Test func withoutNewWindowASessionRowOpensOnlyHere() throws {
        let row = try session(.all.subtracting(.newWindow))
        #expect(row.action("open-new-window") == nil)
        #expect(row.actions.first?.id == "open")
        #expect(row.actions.dropFirst().first?.id == "new-terminal", "⌘↵ moves to the next action")
    }

    /// #1635: a project's workspace is never archived, renamed or forked; what acts on its tabs and folder stays.
    @Test func aProjectsWorkspaceHasNoSessionOnlyAction() throws {
        actions.forkable = [SessionID(host: F.localID, local: "s1")]
        #expect(try Set(["archive", "rename", "fork"]).isSubset(of: session(.all).actions.map(\.id)))
        source.sessions[.local]?[0].layout = SessionLayout(main: [.overview])
        let rows = CurrentSessionPalettePlugin(source: source, actions: actions)
            .items(in: F.context(session: SessionID(host: F.localID, local: "s1"))).map(\.id)
        #expect(!rows.isEmpty && Set(rows).isDisjoint(with: ["this-session:archive", "this-session:rename", "this-session:fork"]))
        #expect(rows.contains("this-session:new-terminal") && rows.contains("this-session:copy-path"))
    }

    @Test func withoutFinderNoRowRevealsInIt() throws {
        let row = try session(.all.subtracting(.revealInFinder))
        #expect(row.action("reveal") == nil)
        #expect(row.action("copy-path") != nil)
        let current = CurrentSessionPalettePlugin(source: source, actions: actions).items(in: F.context(session: SessionID(host: F.localID, local: "s1")))
        #expect(!current.map(\.id).contains("this-session:reveal"))
        #expect(current.map(\.id).contains("this-session:copy-path"))
        let project = try #require(ProjectsPalettePlugin(source: source, actions: actions).items(in: F.context()).first { $0.title == "App" })
        #expect(project.action("reveal") == nil)
        #expect(project.action("new-session") != nil)
    }

    /// A host without a page for them yet (iOS before #1083/#1084) offers no row that would close on nothing.
    @Test func withoutThePagesNoRowOffersThem() throws {
        let row = try session(.all.subtracting([.newSession, .renameSession]))
        #expect(row.action("new-session") == nil)
        #expect(row.action("rename") == nil)
        let projects = ProjectsPalettePlugin(source: source, actions: actions)
        actions.capabilities = .all.subtracting([.newSession, .addProject])
        let items = projects.items(in: F.context())
        #expect(!items.map(\.id).contains("projects:add"))
        let project = try #require(items.first { $0.title == "App" })
        #expect(project.action("new-session") == nil)
        #expect(project.actions.first?.id == "settings")
    }

    @Test func withEverythingTheMacsActionsStay() throws {
        let row = try session(.all)
        #expect(row.action("open-new-window") != nil)
        #expect(row.action("reveal") != nil)
    }
}

/// A host that states no capabilities: the protocol's default (the Mac's), every action offered.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteCapabilitiesDefaultTests {
    @MainActor final class Unstated: PaletteActions {
        func open(session: SessionID, on host: HostRef, newWindow: Bool) {}
        func newTerminal(in session: SessionID, on host: HostRef) {}
        func newSession(in project: ProjectID, on host: HostRef) -> PalettePage? { nil }
        func renameSession(_ session: SessionID, on host: HostRef) -> PalettePage? { nil }
        func newAgent(in session: SessionID, region: LayoutRegion?, on host: HostRef) -> PalettePage? { nil }
        func renameAgent(_ agent: AgentID, in session: SessionID, on host: HostRef) -> PalettePage? { nil }
        func canFork(_ session: Session, on host: HostRef) -> Bool { false }
        func forkSession(_ session: SessionID, on host: HostRef) -> PalettePage? { nil }
        func canRunSetup(_ session: Session, on host: HostRef) -> Bool { false }
        func runSetup(session: SessionID, on host: HostRef) {}
        func addProject(on host: HostRef) -> PalettePage? { nil }
        func showSpace(_ space: SpaceID, on host: HostRef) {}
        func moveProject(_ project: ProjectID, to space: SpaceID, on host: HostRef) {}
        func openProjectSettings(of project: ProjectID, on host: HostRef) {}
        func canSetUp(_ project: Project, on host: HostRef) -> Bool { false }
        func setUp(_ project: ProjectID, on host: HostRef) {}
        func archive(session: SessionID, on host: HostRef) {}
        func stopSession(_ session: SessionID, on host: HostRef) {}
        func removeProject(_ project: ProjectID, on host: HostRef) {}
        func revokeSpawnPlan(session: SessionID, on host: HostRef) {}
        func run(_ command: PaletteAgentCommand, agent: AgentID, on host: HostRef) {}
        func copy(_ text: String) {}
        func revealInFinder(_ path: String) {}
        func openSettings(pane: String) {}
        func openHostSettings(_ host: HostRef) {}
        func setAgentDefault(_ field: HostSettingKey.AgentDefaultField, _ value: String?, provider: ProviderID, on host: HostRef) {}
        func openFile(_ path: String, in session: SessionID, on host: HostRef, reveal: Bool) {}
        func openTranscript(_ target: TranscriptTarget, agent: AgentID, in session: SessionID, on host: HostRef) {}
        func open(_ kind: PaletteOpenKind, region: LayoutRegion?, in session: SessionID, on host: HostRef) {}
        func openPanel(_ panel: String, props: [String: JSONValue]?, region: LayoutRegion?, in session: SessionID, on host: HostRef) async -> String? { nil }
        func showError(_ message: String) {}
    }

    @Test func theDefaultIsEverything() {
        #expect(Unstated().capabilities == .all)
    }
}
