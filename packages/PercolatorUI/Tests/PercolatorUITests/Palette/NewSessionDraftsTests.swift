import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// One scene's per-host New Session drafts (#1083): which project a New Session opens on, reuse, and what drops them.
@MainActor @Suite(.timeLimit(.minutes(1))) struct NewSessionDraftsTests {
    let source = FakeNewSessionSource()
    let app = PaletteFixtures.project("p1", name: "App")
    let site = PaletteFixtures.project("p2", name: "Site", path: "/Users/me/Code/site")
    let gone = PaletteFixtures.project("p9", name: "Gone")
    let other = HostRef(rawValue: "remote:abc")!

    init() {
        source.projects = [app, site]
    }

    private var listed: Set<ProjectID> { [app.id, site.id] }

    private func choose(
        requested: Project? = nil, selected: Project? = nil, kept: Project? = nil, keptIsBlank: Bool = true
    ) -> ProjectID? {
        NewSessionDrafts.project(
            requested: requested?.id, selected: selected?.id, kept: kept?.id, keptIsBlank: keptIsBlank, projects: listed)
    }

    // MARK: Project choice

    @Test func aRequestedProjectWinsOverEverything() {
        #expect(choose(requested: site, selected: app, kept: app, keptIsBlank: false) == site.id)
    }

    @Test func theSelectedProjectWinsOverABlankDraftsLastPick() {
        #expect(choose(selected: site, kept: app) == site.id)
    }

    @Test func aDraftHoldingTextKeepsItsProjectOverTheSelection() {
        #expect(choose(selected: site, kept: app, keptIsBlank: false) == app.id)
    }

    @Test func withNothingSelectedTheDraftsLastPickStays() {
        #expect(choose(kept: site) == site.id)
    }

    @Test func withNothingToGoOnTheProjectStepAsks() {
        #expect(choose() == nil)
    }

    @Test func projectsTheHostNoLongerListsDontCount() {
        #expect(choose(requested: gone, selected: site) == site.id)
        #expect(choose(selected: gone, kept: app) == app.id)
        #expect(choose(selected: gone, kept: gone) == nil)
    }

    // MARK: Drafts

    @Test func aFirstNewSessionWithoutAProjectAsksAndKeepsNoDraft() {
        let drafts = NewSessionDrafts()
        #expect(drafts.draft(on: .local, source: source, requested: nil, selected: nil) == nil)
        #expect(drafts.drafts.isEmpty)
    }

    @Test func aDraftOpensOnTheSelectedProjectAndIsReused() throws {
        let drafts = NewSessionDrafts()
        let first = try #require(drafts.draft(on: .local, source: source, requested: nil, selected: site.id))
        #expect(first.projectID == site.id && first.host == .local)
        let again = try #require(drafts.draft(on: .local, source: source, requested: nil, selected: nil))
        #expect(again === first)
        #expect(again.projectID == site.id)  // the last pick
    }

    /// Reopened while a create is in flight: a new draft on the same project; the answer leaves what is typed in it alone.
    @Test func reopeningDuringACreateStartsANewDraft() async throws {
        let drafts = NewSessionDrafts()
        let first = try #require(drafts.draft(on: .local, source: source, requested: nil, selected: site.id))
        source.holdsCreate = true
        let creating = Task { await first.create(prompt: "one", inBackground: true) }
        #expect(await waitFor { source.created.count == 1 })
        let second = try #require(drafts.draft(on: .local, source: source, requested: nil, selected: nil))
        #expect(second !== first && second.projectID == site.id)
        second.seed("two")
        source.release()
        #expect(await creating.value)
        #expect(second.prompt == "two")
        #expect(drafts.draft(on: .local, source: source, requested: nil, selected: nil) === second)
    }

    /// One refused after another took its place waits until New Session opens with nothing written.
    @Test func aRefusedDraftComesBackOnceNothingElseIsWritten() async throws {
        let drafts = NewSessionDrafts()
        let first = try #require(drafts.draft(on: .local, source: source, requested: nil, selected: app.id))
        first.onRefused = { [weak first] _ in if let first { drafts.noteRefused(first) } }
        source.holdsCreate = true
        source.refusal = ProtocolError(code: .branchExists, message: "taken")
        first.seed("one")
        let creating = Task { await first.create(prompt: "one", inBackground: true) }
        #expect(await waitFor { source.created.count == 1 })
        let second = try #require(drafts.draft(on: .local, source: source, requested: nil, selected: nil))
        second.seed("two")
        source.release()
        #expect(await creating.value == false)
        #expect(drafts.draft(on: .local, source: source, requested: nil, selected: nil) === second, "what is written stays")
        #expect(await second.create(prompt: "two"))
        second.composer.setText("", in: second.composerTarget)
        #expect(drafts.draft(on: .local, source: source, requested: site.id, selected: nil) === second, "asked on another project")
        #expect(drafts.draft(on: .local, source: source, requested: nil, selected: nil) === first)
        #expect(first.prompt == "one")
    }

    @Test func aReusedBlankDraftFollowsTheSelectionAndARequest() throws {
        let drafts = NewSessionDrafts()
        let draft = try #require(drafts.draft(on: .local, source: source, requested: nil, selected: app.id))
        #expect(drafts.draft(on: .local, source: source, requested: nil, selected: site.id) === draft)
        #expect(draft.projectID == site.id)
        #expect(drafts.draft(on: .local, source: source, requested: app.id, selected: site.id) === draft)
        #expect(draft.projectID == app.id)
    }

    @Test func aDraftHoldingAPromptKeepsItsProjectWhenReopened() throws {
        let drafts = NewSessionDrafts()
        let draft = try #require(drafts.draft(on: .local, source: source, requested: nil, selected: app.id))
        draft.seed("Fix the login")
        _ = drafts.draft(on: .local, source: source, requested: nil, selected: site.id)
        #expect(draft.projectID == app.id)
        #expect(draft.prompt == "Fix the login")
    }

    @Test func eachHostHasItsOwnDraft() throws {
        let remote = FakeNewSessionSource()
        remote.projects = [site]
        let drafts = NewSessionDrafts()
        let local = try #require(drafts.draft(on: .local, source: source, requested: nil, selected: app.id))
        let away = try #require(drafts.draft(on: other, source: remote, requested: nil, selected: site.id))
        #expect(local !== away)
        #expect(drafts.drafts.count == 2)
    }

    @Test func aReplacedStoreStartsAFreshDraft() throws {
        let drafts = NewSessionDrafts()
        let old = try #require(drafts.draft(on: .local, source: source, requested: nil, selected: app.id))
        let replaced = FakeNewSessionSource()
        replaced.projects = [app]
        // The old draft's last pick went with it: nothing selected = the project step.
        #expect(drafts.draft(on: .local, source: replaced, requested: nil, selected: nil) == nil)
        #expect(drafts.drafts.isEmpty)
        let fresh = try #require(drafts.draft(on: .local, source: replaced, requested: nil, selected: app.id))
        #expect(fresh !== old)
        #expect(fresh.reads(replaced))
    }

    @Test func theProjectStepsPickMakesOrMovesTheDraft() throws {
        let drafts = NewSessionDrafts()
        let made = try #require(drafts.draft(on: .local, source: source, project: site.id))
        #expect(made.projectID == site.id)
        #expect(drafts.draft(on: .local, source: source, project: app.id) === made)
        #expect(made.projectID == app.id)
        #expect(drafts.draft(on: .local, source: source, project: gone.id) == nil)
    }

    @Test func pruneDropsGoneHostsReplacedStoresAndRemovedProjects() throws {
        let drafts = NewSessionDrafts()
        let remote = FakeNewSessionSource()
        remote.projects = [site]
        _ = try #require(drafts.draft(on: .local, source: source, requested: nil, selected: app.id))
        _ = try #require(drafts.draft(on: other, source: remote, requested: nil, selected: site.id))

        // Not connected (projects unknown): kept.
        drafts.prune([.local: .init(source: source, projects: nil), other: .init(source: remote, projects: nil)])
        #expect(drafts.drafts.count == 2)
        // The project went: dropped.
        drafts.prune([.local: .init(source: source, projects: [site.id]), other: .init(source: remote, projects: [site.id])])
        #expect(drafts.drafts.keys.sorted { $0.rawValue < $1.rawValue } == [other])
        // The store was replaced: dropped.
        drafts.prune([other: .init(source: FakeNewSessionSource(), projects: [site.id])])
        #expect(drafts.drafts.isEmpty)

        _ = drafts.draft(on: other, source: remote, requested: nil, selected: site.id)
        // The host was removed: dropped.
        drafts.prune([:])
        #expect(drafts.drafts.isEmpty)
    }

    @Test func removeAllDropsEveryDraft() {
        let drafts = NewSessionDrafts()
        _ = drafts.draft(on: .local, source: source, requested: nil, selected: app.id)
        drafts.removeAll()
        #expect(drafts.drafts.isEmpty)
    }

    // MARK: Project step

    @Test func theProjectStepListsTheProjectsAndOpensNewSessionOnThePick() throws {
        var opened: [ProjectID] = []
        let page = NewSessionDrafts.projectStep([app, site], on: .local) { project in
            opened.append(project)
            return PalettePage(id: "new-session", title: "New Session", content: .list([]))
        }
        #expect(page.id == NewSessionDrafts.projectStepID)
        #expect(page.title == "New Session")
        guard case .list(let items) = page.content else { Issue.record("not a list"); return }
        #expect(items.map(\.title) == ["App", "Site"])
        #expect(items.map(\.subtitle) == [app.path, site.path])
        let action = try #require(items.last?.actions.first)
        guard case .pushPage(let make) = action.effect else { Issue.record("not a push"); return }
        #expect(make()?.id == "new-session")
        #expect(opened == [site.id])
    }
}
