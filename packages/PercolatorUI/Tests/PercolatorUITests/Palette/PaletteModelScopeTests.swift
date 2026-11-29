import PercolatorClient
import Testing
@testable import PercolatorUI

/// #871: a palette opened inside a scope (⌘F).
@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteModelScopeTests {
    static let commands = PaletteSection(id: "commands", title: "Commands", order: 2)
    static let files = PaletteSection(id: "files", title: "Files", order: 1, isAsync: true)
    static let transcripts = PaletteSection(id: "transcripts", title: "In transcripts", order: 3, isAsync: true)
    let clock = ManualClock()

    func stubs() -> (StubPalettePlugin, StubPalettePlugin) {
        let other = StubPalettePlugin(id: "files", sections: [Self.commands, Self.files])
        other.instant = [PaletteItem(id: "c", title: "login", section: "commands", actions: [])]
        let transcripts = StubPalettePlugin(id: "transcripts", sections: [Self.transcripts])
        transcripts.scopes = [PaletteScope(id: "here", title: "Transcript", sections: ["transcripts"])]
        transcripts.results = [.local: [PaletteItem(id: "t", title: "a hit", section: "transcripts", actions: [])]]
        return (other, transcripts)
    }

    func model(_ plugins: [StubPalettePlugin], scope: String?) -> PaletteModel {
        PaletteModel(
            plugins: plugins, context: PaletteContext(windowHost: .local, hosts: [PaletteHost(ref: .local, name: "This Mac")]),
            clock: clock, debounce: .milliseconds(150), scope: scope)
    }

    func search(_ model: PaletteModel, _ query: String) async {
        model.query = query
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(150))
        _ = await waitFor { !model.isSearching }
    }

    @Test func itOpensInTheScopeAndAsksOnlyItsPlugins() async {
        let (other, transcripts) = stubs()
        let model = model([other, transcripts], scope: "here")
        #expect(model.scope?.id == "here")
        #expect(model.breadcrumb == ["Transcript"])
        await search(model, "login")
        #expect(model.rows.map(\.id) == ["t"])
        #expect(other.asked.isEmpty)
        #expect(transcripts.askedScopes == ["here"])
    }

    @Test func leavingTheScopeSearchesTheRoot() async {
        let (other, transcripts) = stubs()
        let model = model([other, transcripts], scope: "here")
        await search(model, "login")
        model.query = ""
        #expect(model.handle(.backspaceOnEmpty))
        #expect(model.scope == nil)
        await search(model, "login")
        #expect(other.asked == ["login@local"])
        #expect(transcripts.askedScopes == ["here", nil])
    }

    @Test func anUnknownScopeOpensTheRoot() {
        let (other, transcripts) = stubs()
        #expect(model([other, transcripts], scope: "nowhere").scope == nil)
    }
}

/// #1082: the touch field's chips: Sessions, Files and Transcripts (the ⇥ scopes) and the host scope, tapped.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteModelChipTests {
    static let studio = HostRef.remote("h-1")
    static let hosts = [PaletteHost(ref: .local, name: "This Mac"), PaletteHost(ref: studio, name: "Studio")]

    func plugins() -> [StubPalettePlugin] {
        let sessions = StubPalettePlugin(id: "sessions", sections: [PaletteSection(id: "sessions", title: "Sessions", order: 1)])
        sessions.scopes = [PaletteScope(id: "sessions", title: "Sessions", sections: ["sessions"])]
        sessions.instant = [PaletteItem(id: "s", title: "Fix login", section: "sessions", actions: [
            PaletteAction(id: "pick", title: "Pick", effect: .push(PalettePage(id: "pg", title: "Page", content: .list([])))),
        ])]
        let projects = StubPalettePlugin(id: "projects", sections: [PaletteSection(id: "projects", title: "Projects", order: 2)])
        projects.scopes = [PaletteScope(id: "projects", title: "Projects", sections: ["projects"])]
        projects.instant = [PaletteItem(id: "p", title: "App", section: "projects", actions: [])]
        sessions.empty = sessions.instant
        projects.empty = projects.instant
        let transcripts = StubPalettePlugin(id: "transcripts", sections: [PaletteSection(id: "transcripts", title: "In transcripts", order: 4, isAsync: true)])
        transcripts.scopes = [
            PaletteScope(id: "transcripts", title: "Transcripts", sections: ["transcripts"]),
            PaletteScope(id: "transcripts-agent", title: "Transcript", sections: ["transcripts"]),
        ]
        let files = StubPalettePlugin(id: "files", sections: [PaletteSection(id: "files", title: "Files", order: 3, isAsync: true)])
        files.scopes = [PaletteScope(id: "files", title: "Files", sections: ["files"])]
        return [sessions, projects, transcripts, files]
    }

    func model(_ plugins: [StubPalettePlugin], hosts: [PaletteHost] = hosts) -> PaletteModel {
        PaletteModel(plugins: plugins, context: PaletteContext(windowHost: .local, hosts: hosts), clock: ManualClock())
    }

    @Test func theChipsAreSessionsFilesAndTranscriptsInThatOrder() {
        #expect(model(plugins()).chipScopes.map(\.id) == ["sessions", "files", "transcripts"])
    }

    @Test func aChipWhosePluginIsAbsentIsNotShown() {
        #expect(model(Array(plugins().prefix(2))).chipScopes.map(\.id) == ["sessions"])
    }

    @Test func tappingAChipNarrowsAndTappingItAgainLeaves() {
        let model = model(plugins())
        model.query = "fix"
        model.toggleScope("sessions")
        #expect(model.scope?.id == "sessions")
        #expect(model.query.isEmpty, "a chip starts the scope's own search")
        #expect(model.rows.map(\.id) == ["s"])
        model.toggleScope("files")
        #expect(model.scope?.id == "files", "another chip switches")
        model.toggleScope("files")
        #expect(model.scope == nil)
        #expect(Set(model.rows.map(\.id)) == ["s", "p"])
    }

    @Test func chipsShowOnlyAtTheRoot() {
        let model = model(plugins())
        model.handle(.enter)
        #expect(model.page?.id == "pg")
        #expect(model.chipScopes.isEmpty)
        model.toggleScope("files")
        #expect(model.scope == nil)
    }

    @Test func anUnknownChipDoesNothing() {
        let model = model(plugins())
        model.toggleScope("nowhere")
        #expect(model.scope == nil)
    }

    @Test func theHostChipListsTheHostsThenAllAndPicksOne() {
        let model = model(plugins())
        #expect(model.hostScopes == [.host(.local), .host(Self.studio), .all])
        model.query = "fix"
        model.setHostScope(.all)
        #expect(model.hostScope == .all)
        #expect(model.query.isEmpty)
        model.setHostScope(.host(Self.studio))
        #expect(model.hostScopeTitle == "Studio")
        model.setHostScope(.host(.remote("gone")))
        #expect(model.hostScope == .host(Self.studio), "a host that isn't connected is no scope")
    }

    @Test func aPushedPageHasNoHostChip() {
        let model = model(plugins())
        model.query = "fix"
        model.handle(.enter)
        #expect(model.page?.id == "pg")
        #expect(model.hostScopes.isEmpty)
        model.setHostScope(.all)
        #expect(model.hostScope == .host(.local), "the root's scope, not a page's")
    }

    @Test func oneHostHasNoHostChip() {
        #expect(model(plugins(), hosts: [PaletteHost(ref: .local, name: "This Mac")]).hostScopes.isEmpty)
    }
}
