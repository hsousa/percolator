import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite struct ClientSceneStateTests {
    static let project = Fixtures.project()
    static let session = Fixtures.session("main", in: project)
    static let terminal = TerminalInfo(id: TerminalID(host: Fixtures.host, local: "t"), name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))

    static func sessionWithTerminal() -> Session {
        var session = Self.session
        session.terminals = [terminal]
        return session
    }

    @Test func roundTripsThroughItsStringForm() throws {
        var state = ClientSceneState()
        state.selectedSession = Self.session.id
        state.sidebarFilter = "x"
        state.select(.diff, in: Self.session)
        let decoded = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(decoded == state)
    }

    @Test func anEmptyOrGarbledStringRestoresNothing() {
        #expect(ClientSceneState(encoded: "") == nil)
        #expect(ClientSceneState(encoded: "not json") == nil)
        #expect(ClientSceneState(encoded: "{}") == ClientSceneState())
    }

    @Test func selectionResolvesToTheFirstSurfaceOfEachRegionUntilOneIsChosen() {
        let session = Self.sessionWithTerminal()
        let selection = ClientSceneState().selection(in: session)
        #expect(selection.main == .agent(session.agents[0].id))
        #expect(selection.bottom == .terminal(Self.terminal.id))
        #expect(selection.side == nil)
    }

    @Test func selectingASurfaceRecordsItUnderItsRegion() {
        var session = Self.sessionWithTerminal()
        session.layout = SessionLayout(main: [.agent(session.agents[0].id), .diff], bottom: [.terminal(Self.terminal.id)])
        var state = ClientSceneState()
        state.select(.diff, in: session)
        #expect(state.selection(in: session).main == .diff)
        #expect(state.selection(in: session).bottom == .terminal(Self.terminal.id))
    }

    @Test func aSelectionForAClosedTabFallsBackToTheFirstOpenOne() {
        var session = Self.sessionWithTerminal()
        session.layout = SessionLayout(main: [.agent(session.agents[0].id), .diff])
        var state = ClientSceneState()
        state.select(.diff, in: session)
        session.layout = SessionLayout(main: [.agent(session.agents[0].id)])
        #expect(state.selection(in: session).main == .agent(session.agents[0].id))
    }

    @Test func reconcilingDropsSessionsThatAreGoneAndTheirSelections() {
        var gone = Fixtures.session("old", in: Self.project)
        gone.layout = SessionLayout(main: [.agent(gone.agents[0].id), .diff])
        var live = Self.session
        live.layout = SessionLayout(main: [.agent(live.agents[0].id), .diff])
        var state = ClientSceneState()
        state.selectedSession = gone.id
        state.select(.diff, in: gone)
        state.select(.diff, in: live)
        #expect(state.selections.count == 2)
        let result = state.reconciled(with: [live])
        #expect(result.selectedSession == nil)
        #expect(result.selections.keys.contains(Self.session.id.description))
        #expect(!result.selections.keys.contains(gone.id.description))
        #expect(state.reconciled(with: []).selections.isEmpty)
    }

    @Test func reconcilingKeepsASelectedSessionThatStillExists() {
        var state = ClientSceneState()
        state.selectedSession = Self.session.id
        #expect(state.reconciled(with: [Self.session]).selectedSession == Self.session.id)
    }

    @Test func aStringWrittenWithProjectFoldingStillDecodes() throws {
        // Written while sidebar projects could be collapsed: the key is ignored, the rest kept.
        let old = try #require(ClientSceneState(encoded: #"{"collapsedProjects":["\#(Self.project.id.description)"],"sidebarFilter":"x","showArchived":["\#(Self.project.id.description)"]}"#))
        #expect(old.sidebarFilter == "x")
        #expect(!old.encoded().contains("collapsedProjects"))
        #expect(!old.encoded().contains("showArchived"))
    }

    @Test func aStringWrittenWithShowArchivedStillDecodesAndDropsTheKey() throws {
        // Written while the sidebar could list a project's archived sessions: the key is ignored, the rest kept.
        let old = try #require(ClientSceneState(encoded: #"{"selectedSession":"\#(Self.session.id.description)","showArchived":["\#(Self.project.id.description)"]}"#))
        #expect(old.selectedSession == Self.session.id)
        #expect(!old.encoded().contains("showArchived"))
    }

    @Test func aLegacyShowArchivedOfAnUnreadableFormStillDecodes() throws {
        let old = try #require(ClientSceneState(encoded: #"{"sidebarFilter":"x","showArchived":42}"#))
        #expect(old.sidebarFilter == "x")
    }

    // MARK: archived sessions

    static func archivedState() -> (Session, ClientSceneState) {
        var archived = sessionWithDiff("old")
        archived.status = .archived
        var state = ClientSceneState()
        state.selectedSession = archived.id
        state.select(.diff, in: archived)
        state.setFocus(.diff, in: archived)
        state.setDraft("draft", for: archived.agents[0].id)
        return (archived, state)
    }

    @Test func reconcilingKeepsAnArchivedSession() {
        // Opened from the Home tab's history: it is listed in no sidebar, yet stays selected with its tabs and draft.
        let (archived, state) = Self.archivedState()
        let result = state.reconciled(with: [Self.session, archived])
        #expect(result.selectedSession == archived.id)
        #expect(result.selections.keys.contains(archived.id.description))
        #expect(result.focus.keys.contains(archived.id.description))
        #expect(result.draft(for: archived.agents[0].id) == "draft")
    }

    @Test func reconcilingDropsADeletedArchivedSession() {
        let state = Self.archivedState().1
        let result = state.reconciled(with: [Self.session])
        #expect(result.selectedSession == nil)
        #expect(result.selections.isEmpty)
        #expect(result.focus.isEmpty)
        #expect(result.drafts.isEmpty)
    }

    // MARK: reveal

    @Test func revealingAnArchivedSessionChangesNothingAndKeepsItSelectable() {
        let (archived, initial) = Self.archivedState()
        var filtered = initial
        filtered.sidebarFilter = "zzz"
        var state = filtered
        state.reveal(archived, in: [Self.project])
        // No sidebar lists it, so a filter that hides it is kept.
        #expect(state == filtered)
        #expect(state.reconciled(with: [archived]).selectedSession == archived.id)
    }

    @Test func revealingASessionTheFilterHidesClearsTheFilter() {
        var state = ClientSceneState()
        state.sidebarFilter = "zzz"
        state.reveal(Self.session, in: [Self.project])
        #expect(state.sidebarFilter == "")
    }

    @Test func revealingASessionTheFilterMatchesKeepsTheFilter() {
        var state = ClientSceneState()
        state.sidebarFilter = " MAI "
        state.reveal(Self.session, in: [Self.project])
        #expect(state.sidebarFilter == " MAI ")
        state.sidebarFilter = "dem"
        state.reveal(Self.session, in: [Self.project])
        #expect(state.sidebarFilter == "dem", "the project's name matches")
    }

    @Test func revealingALiveSessionWithNoFilterChangesNothing() {
        var state = ClientSceneState()
        state.reveal(Self.session, in: [Self.project])
        #expect(state == ClientSceneState())
        state.sidebarFilter = "   "
        state.reveal(Self.session, in: [Self.project])
        #expect(state.sidebarFilter == "   ")
    }

    @Test func theSelectedHostRoundTripsAndAnOldStringStillDecodes() throws {
        var state = ClientSceneState()
        state.selectedHost = .remote("h-0a1b2c3d")
        state.selectedSession = Self.session.id
        let decoded = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(decoded == state)
        #expect(state.encoded().contains(#""selectedHost":"remote:h-0a1b2c3d""#))
        // Written before hosts existed: no selectedHost key, so This Mac.
        let old = try #require(ClientSceneState(encoded: #"{"selectedSession":"\#(Self.session.id.description)","sidebarFilter":"x"}"#))
        #expect(old.selectedHost == nil)
        #expect(old.selectedSession == Self.session.id)
        #expect(old.sidebarFilter == "x")
        // A host in a form this version can't read falls back to This Mac and keeps the rest.
        let odd = try #require(ClientSceneState(encoded: #"{"selectedHost":"cloud:x","sidebarFilter":"y"}"#))
        #expect(odd.selectedHost == nil)
        #expect(odd.sidebarFilter == "y")
    }

    @Test func aSelectedHostThatIsNoLongerKnownResetsToThisMac() {
        var state = ClientSceneState()
        state.selectedHost = .remote("h-0a1b2c3d")
        state.selectedSession = Self.session.id
        #expect(state.reconciled(withHosts: [.local, .remote("h-0a1b2c3d")]).selectedHost == .remote("h-0a1b2c3d"))
        let reset = state.reconciled(withHosts: [.local, .remote("h-ffffffff")])
        #expect(reset.selectedHost == nil)
        // The session belonged to the removed host, so it goes with it.
        #expect(reset.selectedSession == nil)
        // Reconciling sessions keeps the host.
        #expect(state.reconciled(with: [Self.session]).selectedHost == .remote("h-0a1b2c3d"))
        #expect(ClientSceneState().reconciled(withHosts: []).selectedHost == nil)
    }

    @Test func thisMacHasOneForm() throws {
        var state = ClientSceneState()
        state.selectedHost = .local
        #expect(state.selectedHost == nil)
        #expect(state == ClientSceneState())
        #expect(ClientSceneState(selectedHost: .local).selectedHost == nil)
        let decoded = try #require(ClientSceneState(encoded: #"{"selectedHost":"local"}"#))
        #expect(decoded.selectedHost == nil)
        #expect(decoded == ClientSceneState())
    }

    // MARK: focus

    static func sessionWithDiff(_ name: String = "main") -> Session {
        var session = Fixtures.session(name, in: project)
        session.layout = SessionLayout(main: [.agent(session.agents[0].id), .diff])
        return session
    }

    @Test func focusRoundTripsPerSession() {
        let session = Self.sessionWithDiff()
        var state = ClientSceneState()
        #expect(state.focus(in: session) == nil)
        state.setFocus(.diff, in: session)
        #expect(state.focus(in: session) == .diff)
    }

    @Test func aFocusOnAClosedTabResolvesToNil() {
        var session = Self.sessionWithDiff()
        var state = ClientSceneState()
        state.setFocus(.diff, in: session)
        session.layout = SessionLayout(main: [.agent(session.agents[0].id)])
        #expect(state.focus(in: session) == nil)
    }

    @Test func settingFocusOnASurfaceThatIsNotOpenIsIgnored() {
        let session = Self.sessionWithDiff()
        var state = ClientSceneState()
        state.setFocus(.terminal(Self.terminal.id), in: session)
        #expect(state.focus(in: session) == nil)
        #expect(state.focus.isEmpty)
    }

    @Test func rememberedFocusIsRecordedBeforeTheLayoutHasTheTabAndCountsOnceItDoes() {
        var session = Self.sessionWithDiff()
        var state = ClientSceneState()
        let terminal = Surface.terminal(Self.terminal.id)
        state.rememberFocus(terminal, in: session.id)
        #expect(state.focus(in: session) == nil, "validated on read: not open yet")
        session.layout = SessionLayout(main: [.agent(session.agents[0].id), .diff], bottom: [terminal])
        #expect(state.focus(in: session) == terminal)
    }

    @Test func rememberedSelectionIsRecordedBeforeTheLayoutHasTheTab() {
        var session = Self.sessionWithDiff()
        var state = ClientSceneState()
        let terminal = Surface.terminal(Self.terminal.id)
        state.rememberSelection(terminal, in: .bottom, session: session.id)
        #expect(state.selection(in: session).bottom == nil)
        session.layout = SessionLayout(main: [.agent(session.agents[0].id), .diff], bottom: [Surface.terminal(TerminalID(host: Self.terminal.id.host, local: "other")), terminal])
        #expect(state.selection(in: session).bottom == terminal)
    }

    @Test func focusIsIndependentPerSession() {
        let a = Self.sessionWithDiff("a")
        let b = Self.sessionWithDiff("b")
        var state = ClientSceneState()
        state.setFocus(.diff, in: a)
        #expect(state.focus(in: b) == nil)
        state.setFocus(.agent(b.agents[0].id), in: b)
        #expect(state.focus(in: a) == .diff)
        #expect(state.focus(in: b) == .agent(b.agents[0].id))
    }

    @Test func reconcilingPrunesFocusOfGoneSessionsButKeepsArchivedOnes() {
        var archived = Self.sessionWithDiff("old")
        archived.status = .archived
        let live = Self.sessionWithDiff("main")
        let gone = Self.sessionWithDiff("gone")
        var state = ClientSceneState()
        state.setFocus(.diff, in: archived)
        state.setFocus(.diff, in: live)
        state.setFocus(.diff, in: gone)
        #expect(state.focus.count == 3)
        let result = state.reconciled(with: [live, archived])
        #expect(Set(result.focus.keys) == [live.id.description, archived.id.description])
        #expect(state.reconciled(with: []).focus.isEmpty)
    }

    @Test func focusSurvivesTheStringFormAndAnOlderStringHasNone() throws {
        let session = Self.sessionWithDiff()
        var state = ClientSceneState()
        state.setFocus(.diff, in: session)
        let decoded = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(decoded == state)
        #expect(decoded.focus(in: session) == .diff)
        let old = try #require(ClientSceneState(encoded: #"{"sidebarFilter":"x"}"#))
        #expect(old.focus.isEmpty)
    }

    // MARK: drafts

    @Test func draftsAreKeptPerAgentAndAnEmptyOneIsRemoved() {
        let a = Self.session.agents[0].id
        let b = AgentID(host: Fixtures.host, local: "other")
        var state = ClientSceneState()
        #expect(state.draft(for: a) == "")
        state.setDraft("hello", for: a)
        state.setDraft("world", for: b)
        #expect(state.draft(for: a) == "hello")
        #expect(state.draft(for: b) == "world")
        state.setDraft("", for: a)
        #expect(state.drafts.keys.contains(a.description) == false)
        #expect(state.draft(for: b) == "world")
    }

    @Test func reconcilingPrunesDraftsOfGoneAgentsButKeepsArchivedSessionsOnes() {
        var archived = Self.sessionWithDiff("old")
        archived.status = .archived
        let live = Self.sessionWithDiff("main")
        let gone = AgentID(host: Fixtures.host, local: "gone")
        var state = ClientSceneState()
        state.setDraft("a", for: live.agents[0].id)
        state.setDraft("b", for: archived.agents[0].id)
        state.setDraft("c", for: gone)
        let result = state.reconciled(with: [live, archived])
        #expect(result.drafts == [live.agents[0].id.description: "a", archived.agents[0].id.description: "b"])
        #expect(state.reconciled(with: []).drafts.isEmpty)
    }

    @Test func draftsSurviveTheStringFormAndAnOlderStringHasNone() throws {
        var state = ClientSceneState()
        state.setDraft("multi\nline \"quoted\"", for: Self.session.agents[0].id)
        let decoded = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(decoded == state)
        #expect(decoded.draft(for: Self.session.agents[0].id) == "multi\nline \"quoted\"")
        let old = try #require(ClientSceneState(encoded: #"{"sidebarFilter":"x"}"#))
        #expect(old.drafts.isEmpty)
    }

    // MARK: draft attachments (#130)

    private static func attachmentDraft() -> ComposerAttachments {
        var draft = ComposerAttachments()
        _ = draft.add(name: "a", kind: .file, size: 1, token: UploadToken())
        return draft
    }

    @Test func draftAttachmentsAreKeptPerAgentAndAnEmptyOneIsRemoved() {
        let agent = Self.session.agents[0].id
        var state = ClientSceneState()
        let draft = Self.attachmentDraft()
        state.setDraftAttachments(draft, for: agent)
        #expect(state.draftAttachments(for: agent) == draft) // in memory: the uploading item and its token stay
        state.setDraftAttachments(ComposerAttachments(), for: agent)
        #expect(state.draftAttachments.isEmpty)
    }

    @Test func aStateWrittenBeforeDraftAttachmentsDecodesWithNone() throws {
        let state = try #require(ClientSceneState(encoded: #"{"sidebarFilter":"x","drafts":{"h:a":"hi"}}"#))
        #expect(state.draftAttachments.isEmpty)
        #expect(state.drafts == ["h:a": "hi"])
    }

    @Test func hostileDraftAttachmentsDropOnlyWhatCantBeRead() throws {
        let state = try #require(ClientSceneState(encoded: #"{"drafts":{"h:a":"hi"},"draftAttachments":{"h:a":{"items":"x"},"h:b":7}}"#))
        #expect(state.drafts == ["h:a": "hi"])
        #expect(state.draftAttachments["h:b"] == nil)
        #expect(state.draftAttachments["h:a"] == nil) // decoded empty: not stored
        let wrongShape = try #require(ClientSceneState(encoded: #"{"drafts":{"h:a":"hi"},"draftAttachments":[1]}"#))
        #expect(wrongShape.drafts == ["h:a": "hi"])
        #expect(wrongShape.draftAttachments.isEmpty)
    }

    @Test func reconcilingDropsDraftAttachmentsOfGoneAgents() {
        var archived = Self.sessionWithDiff("old")
        archived.status = .archived
        let live = Self.sessionWithDiff("main")
        let gone = AgentID(host: Fixtures.host, local: "gone")
        var state = ClientSceneState()
        state.setDraftAttachments(Self.attachmentDraft(), for: live.agents[0].id)
        state.setDraftAttachments(Self.attachmentDraft(), for: archived.agents[0].id)
        state.setDraftAttachments(Self.attachmentDraft(), for: gone)
        let result = state.reconciled(with: [live, archived])
        #expect(Set(result.draftAttachments.keys) == [live.agents[0].id.description, archived.agents[0].id.description])
        #expect(state.reconciled(with: []).draftAttachments.isEmpty)
    }

    @Test func draftAttachmentsSurviveTheStringFormKeepingOnlyReadyItems() throws {
        let agent = Self.session.agents[0].id
        var state = ClientSceneState()
        var draft = ComposerAttachments()
        let ready = UploadToken(), uploading = UploadToken()
        _ = draft.add(name: "a", kind: .image, size: 1, token: ready)
        _ = draft.add(name: "b", kind: .file, size: 1, token: uploading)
        let info = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "a", kind: .image, mimeType: "image/png", size: 1)
        draft.apply([ready: .ready(info)])
        state.setDraftAttachments(draft, for: agent)
        let restored = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(restored.draftAttachments(for: agent).items.map(\.number) == [1])
        #expect(restored.draftAttachments(for: agent).nextNumber == 3)
    }

    @Test func aDraftWithNoReadyItemsIsNotPersisted() throws {
        let agent = Self.session.agents[0].id
        var state = ClientSceneState()
        state.setDraftAttachments(Self.attachmentDraft(), for: agent)
        let restored = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(restored.draftAttachments.isEmpty)
    }

    // MARK: collapsed groups

    @Test func collapsedGroupsRoundTripAndAreScopedToTheShownHost() throws {
        var state = ClientSceneState()
        state.setGroup("/Users/h/Code", collapsed: true)
        #expect(state.isCollapsed(group: "/Users/h/Code"))
        #expect(state.collapsedParentPaths == ["/Users/h/Code"])
        let decoded = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(decoded == state)
        state.selectHost(.remote("h-1"))
        #expect(!state.isCollapsed(group: "/Users/h/Code"))
        #expect(state.collapsedParentPaths.isEmpty)
        state.selectHost(.local)
        #expect(state.isCollapsed(group: "/Users/h/Code"))
    }

    @Test func expandingRemovesTheGroupAndIsIdempotent() {
        var state = ClientSceneState()
        state.setGroup("/a", collapsed: true)
        state.setGroup("/a", collapsed: false)
        state.setGroup("/a", collapsed: false)
        #expect(state.collapsedGroups.isEmpty)
    }

    @Test func anOldStringWithoutCollapsedGroupsDecodesToNone() throws {
        let old = try #require(ClientSceneState(encoded: #"{"sidebarFilter":"x"}"#))
        #expect(old.collapsedGroups.isEmpty)
    }

    @Test func aMalformedCollapsedGroupsFieldKeepsTheRestOfTheState() throws {
        let state = try #require(ClientSceneState(encoded: #"{"sidebarFilter":"x","collapsedGroups":{"a":1}}"#))
        #expect(state.sidebarFilter == "x")
        #expect(state.collapsedGroups.isEmpty)
    }

    @Test func showingASessionExpandsItsProjectsGroup() {
        let project = Fixtures.project("p")
        let session = Fixtures.session("s", in: project)
        var state = ClientSceneState()
        state.setGroup(project.parentPath, collapsed: true)
        state.setGroup("/other", collapsed: true)
        state.expandGroup(containing: session, in: [project])
        #expect(!state.isCollapsed(group: project.parentPath))
        #expect(state.isCollapsed(group: "/other"))
    }

    @Test func expandingForASessionWhoseProjectIsUnknownChangesNothing() {
        var state = ClientSceneState()
        state.setGroup("/a", collapsed: true)
        state.expandGroup(containing: Self.session, in: [])
        #expect(state.isCollapsed(group: "/a"))
    }

    @Test func aRemovedHostsCollapsedGroupsAreDropped() {
        var state = ClientSceneState()
        state.setGroup("/a", collapsed: true)
        state.selectHost(.remote("h-1"))
        state.setGroup("/b", collapsed: true)
        state.selectHost(.local)
        let result = state.reconciled(withHosts: [.local])
        #expect(result.collapsedGroups.count == 1)
        #expect(result.isCollapsed(group: "/a"))
        #expect(state.reconciled(withHosts: [.local, .remote("h-1")]).collapsedGroups.count == 2)
    }

    // MARK: Files (#226)

    @Test func filesStateRoundTripsAndIsDroppedWithItsSession() throws {
        let other = Fixtures.session("other", in: Self.project)
        var state = ClientSceneState()
        state.setFilesState(FilesViewState(expanded: ["b", "a"], selected: "a/x.swift"), for: Self.session.id)
        state.setFilesState(FilesViewState(expanded: ["c"]), for: other.id)
        #expect(state.filesState(for: Self.session.id) == FilesViewState(expanded: ["a", "b"], selected: "a/x.swift"))
        #expect(state.filesState(for: Self.session.id).expanded == ["a", "b"])
        let restored = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(restored == state)
        let kept = restored.reconciled(with: [Self.session])
        #expect(kept.files.keys.sorted() == [Self.session.id.description])
        #expect(restored.reconciled(with: []).files.isEmpty)
        // Unknown session: an empty state, nothing stored.
        #expect(state.filesState(for: SessionID(host: Fixtures.host, local: "nope")) == FilesViewState())
    }

    @Test func anEmptyFilesStateIsNotStored() {
        var state = ClientSceneState()
        state.setFilesState(FilesViewState(expanded: ["a"]), for: Self.session.id)
        state.setFilesState(FilesViewState(), for: Self.session.id)
        #expect(state.files.isEmpty)
        #expect(!state.encoded().contains("\"a\""))
        state.setFilesState(FilesViewState(selected: "README.md"), for: Self.session.id)
        #expect(state.files.count == 1)
    }

    @Test func aStateWrittenBeforeFilesExistedDecodesWithNone() throws {
        let older = try #require(ClientSceneState(encoded: #"{"sidebarFilter":"x","drafts":{"h:a":"hi"}}"#))
        #expect(older.files.isEmpty)
        #expect(older.sidebarFilter == "x")
        #expect(older.drafts == ["h:a": "hi"])
    }

    @Test func hostileFilesValuesDropOnlyWhatCantBeRead() throws {
        let garbage = try #require(ClientSceneState(encoded: #"{"sidebarFilter":"x","files":42}"#))
        #expect(garbage.files.isEmpty)
        #expect(garbage.sidebarFilter == "x")

        let mixed = try #require(ClientSceneState(encoded: """
            {"files":{"h:good":{"expanded":["b","a","a"],"selected":"a/x"},"h:bad":7,"h:badFields":{"expanded":3,"selected":["no"]},\
            "h:halfBad":{"expanded":"nope","selected":"keep"},"h:empty":{}}}
            """))
        #expect(mixed.files["h:good"] == FilesViewState(expanded: ["a", "b"], selected: "a/x"))
        #expect(mixed.files["h:good"]?.expanded == ["a", "b"])
        #expect(mixed.files["h:halfBad"] == FilesViewState(selected: "keep"))
        // Unreadable or empty entries are not kept.
        #expect(mixed.files.keys.sorted() == ["h:good", "h:halfBad"])
    }

    @Test func filesStateKeepsAtMostFiveHundredExpandedFolders() throws {
        let many = Set((0 ..< 600).map { "d\($0)" })
        let state = FilesViewState(expanded: many)
        #expect(state.expanded.count == FilesViewState.maxExpanded)
        #expect(state.expanded == state.expanded.sorted())
        let list = (0 ..< 600).map { "\"d\($0)\"" }.joined(separator: ",")
        let decoded = try #require(ClientSceneState(encoded: #"{"files":{"h:s":{"expanded":["# + list + "]}}}"))
        #expect(decoded.files["h:s"]?.expanded.count == FilesViewState.maxExpanded)
    }
}
