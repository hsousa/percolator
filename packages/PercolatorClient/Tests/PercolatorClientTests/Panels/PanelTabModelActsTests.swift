import Foundation
import Observation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `PanelTabModel`'s side of a click (#1424): each click goes with its key, what the daemon answers for this client
/// (copy, show, a project pick) is carried out, and every client's clicks show from the view's `acts`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelTabModelActsTests {
    typealias FakeSource = PanelTabModelTests.FakeSource

    @MainActor @Observable final class Effects: PanelEffects {
        var copied: [String] = []
        var shown: [SessionID] = []
        var inserted: [(PanelComposerInsert, SessionID)] = []
        var configured: [PanelTabKey] = []
        var opened: [Surface] = []
        func showOpened(_ tab: Surface) { opened.append(tab) }
        func showSettings(of tab: PanelTabKey) { configured.append(tab) }
        func copy(_ text: String) { copied.append(text) }
        func show(session: SessionID) { shown.append(session) }
        func insert(_ insert: PanelComposerInsert, in session: SessionID) { inserted.append((insert, session)) }
    }

    private func started(_ source: FakeSource, effects: Effects? = nil) async -> PanelTabModel {
        let model = PanelTabModel(key: PanelTabModelTests.key, source: source, clock: ManualClock())
        model.effects = effects
        model.start()
        await waitUntil { model.phase != .loading }
        return model
    }

    @Test func eachClickGoesWithItsKey() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try PanelTabModelTests.listTree()))
        let model = await started(source)
        model.run(try #require(model.row("b")?.actions?.first), id: "panel-action-b-0", rows: ["b"])
        await waitUntil { !model.hasActInFlight && source.acts.count == 1 }
        model.flipCheck(try #require(model.row("a")))
        await waitUntil { !model.hasActInFlight && source.acts.count == 2 }
        model.select(["a"])
        await waitUntil { !model.hasActInFlight && source.acts.count == 3 }
        #expect(source.actKeys == ["panel-action-b-0", "panel-check-a", nil])
        await model.stop()
    }

    /// #1659: a web link in Markdown goes to the daemon; any other is never sent, and a refusal shows.
    @Test func onlyAWebLinkIsSentAndItsRefusalShows() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try PanelTabModelTests.listTree()))
        let model = await started(source)
        for other in ["mailto:a@b.c", "file:///etc/hosts", "docs/x.md", "#top", "javascript:alert(1)"] {
            model.openLink(try #require(URL(string: other)))
        }
        #expect(!model.hasActInFlight)
        model.openLink(try #require(URL(string: "HTTPS://example.com/a?b=c#d")))
        await waitUntil { !model.hasActInFlight && source.acts.count == 1 }
        #expect(source.acts == [.link(url: "HTTPS://example.com/a?b=c#d")] && model.actionError == nil)
        source.actResult = .failure(ProtocolError(code: .invalidRequest, message: "Not declared"))
        model.openLink(try #require(URL(string: "https://example.com")))
        await waitUntil { model.actionError == "Not declared" }
        await model.stop()
    }

    @Test func copyAndShowAreCarriedOutByTheHostsEffects() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try PanelTabModelTests.listTree()))
        let effects = Effects()
        let model = await started(source, effects: effects)
        let action = try #require(model.row("b")?.actions?.first)
        source.actResult = .success(PanelActed(effect: .copy("main")))
        model.run(action, id: "panel-action-b-0", rows: nil)
        await waitUntil { effects.copied == ["main"] }
        let other = SessionID(host: Fixtures.host, local: "new")
        source.actResult = .success(PanelActed(effect: .show(other)))
        model.run(action, id: "panel-action-b-0", rows: nil)
        await waitUntil { effects.shown == [other] }
        #expect(model.projectPick == nil && model.actionError == nil)
        await model.stop()
    }

    /// #1568: the Configure button opens the sheet of this panel's tab, in the window that was clicked.
    @Test func aConfigureClickShowsTheTabsSettings() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try PanelTabModelTests.listTree()))
        let effects = Effects()
        let model = await started(source, effects: effects)
        source.actResult = .success(PanelActed(effect: .settings))
        model.run(try #require(model.row("b")?.actions?.first), id: "panel-action-b-0", rows: nil)
        await waitUntil { effects.configured == [PanelTabModelTests.key] }
        #expect(model.actionError == nil)
        await model.stop()
    }

    /// #1695: a click, a link and a callback's `then` alike: the answer alone says a tab opened.
    @Test func theTabAClickOpenedIsShownByTheWindowThatClicked() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try PanelTabModelTests.listTree()))
        let effects = Effects()
        let model = await started(source, effects: effects)
        let action = try #require(model.row("b")?.actions?.first)
        model.run(action, id: "panel-action-b-0", rows: nil)
        await waitUntil { !model.hasActInFlight && source.acts.count == 1 }
        #expect(effects.opened.isEmpty, "nothing opened")

        let page = Surface.browser(BrowserTabID(host: Fixtures.host, local: "b"))
        source.actResult = .success(PanelActed(openedTab: page))
        model.run(action, id: "panel-action-b-0", rows: nil)
        await waitUntil { effects.opened == [page] }
        model.openLink(try #require(URL(string: "https://example.com")))
        await waitUntil { effects.opened == [page, page] }

        source.actResult = .failure(ProtocolError(code: .invalidRequest, message: "No"))
        model.run(action, id: "panel-action-b-0", rows: nil)
        await waitUntil { model.actionError == "No" }
        #expect(effects.opened.count == 2)

        // The tab was left while the program ran: nobody is taken anywhere.
        source.actResult = .success(PanelActed(openedTab: page))
        source.holdsActs = true
        model.run(action, id: "panel-action-b-0", rows: nil)
        await waitUntil { source.heldActs.count == 1 }
        await model.stop()
        source.resumeActs()
        #expect(await staysFalse(for: .milliseconds(100)) { effects.opened.count > 2 })
    }

    @Test func anInsertGoesToTheHostWithThePanelsSession() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try PanelTabModelTests.listTree()))
        let effects = Effects()
        let model = await started(source, effects: effects)
        let insert = PanelComposerInsert(agentID: AgentID(host: Fixtures.host, local: "a"), content: .text("See #12"))
        source.actResult = .success(PanelActed(effect: .insert(insert)))
        model.run(try #require(model.row("b")?.actions?.first), id: "panel-action-b-0", rows: nil)
        await waitUntil { effects.inserted.count == 1 }
        #expect(effects.inserted.first?.0 == insert && effects.inserted.first?.1 == PanelTabModelTests.key.session)
        await model.stop()
    }

    @Test func aProjectPickWaitsForThePersonAndGoesBackUnderTheClicksKey() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try PanelTabModelTests.listTree()))
        let effects = Effects()
        let model = await started(source, effects: effects)
        let projects = [ProjectID(host: Fixtures.host, local: "p1"), ProjectID(host: Fixtures.host, local: "p2")]
        source.actResult = .success(PanelActed(effect: .pickProject(token: "t", remote: "https://x/r.git", projects: projects)))
        model.run(try #require(model.row("b")?.actions?.first), id: "panel-action-b-0", rows: nil)
        await waitUntil { model.projectPick != nil }
        #expect(model.projectPick == PanelProjectPick(token: "t", remote: "https://x/r.git", projects: projects, key: "panel-action-b-0"))

        let made = SessionID(host: Fixtures.host, local: "made")
        source.actResult = .success(PanelActed(effect: .show(made)))
        let shown = try #require(model.projectPick)
        model.pick(shown, project: projects[1])
        #expect(model.projectPick == nil)
        await waitUntil { effects.shown == [made] }
        #expect(source.acts.last == .pick(token: "t", project: projects[1]) && source.actKeys.last == "panel-action-b-0")

        // Cancelled: nothing is sent.
        source.actResult = .success(PanelActed(effect: .pickProject(token: "u", remote: "r", projects: [])))
        model.run(try #require(model.row("b")?.actions?.first), id: "panel-action-b-0", rows: nil)
        await waitUntil { model.projectPick?.token == "u" }
        model.cancelPick()
        #expect(await staysFalse(for: .milliseconds(100)) { source.acts.count > 3 })
        // The dialog's dismissal cleared the pick before its button ran: the presented pick still goes.
        source.actResult = .success(PanelActed(effect: .pickProject(token: "w", remote: "r", projects: [])))
        model.run(try #require(model.row("b")?.actions?.first), id: "panel-action-b-0", rows: nil)
        await waitUntil { model.projectPick?.token == "w" }
        let presented = try #require(model.projectPick)
        model.cancelPick()
        model.pick(presented, project: projects[0])
        await waitUntil { source.acts.last == .pick(token: "w", project: projects[0]) }

        // A refused pick shows why.
        source.actResult = .success(PanelActed(effect: .pickProject(token: "v", remote: "r", projects: [])))
        model.run(try #require(model.row("b")?.actions?.first), id: "panel-action-b-0", rows: nil)
        await waitUntil { model.projectPick?.token == "v" }
        source.actResult = .failure(ProtocolError(code: .panelActionGone, message: "That choice is no longer open"))
        model.pick(try #require(model.projectPick), project: projects[0])
        await waitUntil { model.actionError == "That choice is no longer open" }
        await model.stop()
    }

    @Test func everyClientsClicksShowFromTheViewsActs() async throws {
        let source = FakeSource()
        let tree = try PanelTabModelTests.listTree()
        source.answer = .success(PanelTabModelTests.view(tree))
        let model = await started(source)
        #expect(!model.isBusy("panel-action-b-0") && model.actFailure("panel-action-b-0") == nil)
        var view = PanelTabModelTests.view(tree)
        view.acts = ["panel-action-b-0": .running, "panel-check-a": .failed("No network")]
        source.emit(view)
        await waitUntil { model.view?.acts != nil }
        #expect(model.isBusy("panel-action-b-0") && model.actFailure("panel-action-b-0") == nil)
        #expect(!model.isBusy("panel-check-a") && model.actFailure("panel-check-a") == "No network")
        // Busy from the view ignores this client's click too.
        model.run(try #require(model.row("b")?.actions?.first), id: "panel-action-b-0", rows: nil)
        #expect(await staysFalse(for: .milliseconds(100)) { !source.acts.isEmpty })
        await model.stop()
    }

    @Test func anEffectArrivingAfterStopIsDropped() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try PanelTabModelTests.listTree()))
        let effects = Effects()
        let model = await started(source, effects: effects)
        source.holdsActs = true
        source.actResult = .success(PanelActed(effect: .copy("late")))
        model.run(try #require(model.row("b")?.actions?.first), id: "panel-action-b-0", rows: nil)
        await waitUntil { source.heldActs.count == 1 }
        await model.stop()
        source.resumeActs()
        #expect(await staysFalse(for: .milliseconds(100)) { !effects.copied.isEmpty })
    }

    @Test func aPickOffersItsMatchesInOrderElseEveryProjectOfTheHost() async throws {
        let source = FakeSource()
        func project(_ local: String) -> Project {
            Project(id: ProjectID(host: Fixtures.host, local: local), name: local, path: "/\(local)", isGitRepository: true)
        }
        source.projects = [project("a"), project("b"), project("c")]
        source.answer = .success(PanelTabModelTests.view(try PanelTabModelTests.listTree()))
        let model = await started(source)
        let matches = PanelProjectPick(token: "t", remote: "r", projects: [project("c").id, project("gone").id, project("a").id], key: nil)
        #expect(model.choices(for: matches).map(\.name) == ["c", "a"])
        let none = PanelProjectPick(token: "t", remote: "r", projects: [], key: nil)
        #expect(model.choices(for: none).map(\.name) == ["a", "b", "c"])
        #expect(none.id == "t")
        await model.stop()
    }

    /// The daemon answers a click after its run: the tree that run printed is usually here before the answer.
    @Test func aTreeArrivingBeforeTheAnswerSettlesTheDetailAndTheCheck() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try PanelTabModelTests.listTree()))
        let model = await started(source)
        let row = try #require(model.row("a"))
        source.holdsActs = true
        model.select(["a"])
        model.flipCheck(row)
        await waitUntil { source.heldActs.count == 2 }
        #expect(model.detailLoad(row: "a") == .loading && model.checkValue(row) == true)
        // The run's tree: no detail for `a`, its check still off (the program refused the flip).
        source.emit(PanelTabModelTests.view(try PanelTabModelTests.listTree(), at: 2))
        await waitUntil { model.view?.updatedAt == Date(timeIntervalSince1970: 2) }
        #expect(model.checkValue(row) == true, "still in flight")
        source.resumeActs()
        await waitUntil { !model.hasActInFlight }
        #expect(model.detailLoad(row: "a") == .failed(PanelTabModel.missingDetailMessage))
        #expect(model.checkValue(row) == false)
        await model.stop()
    }

    @Test func aClicksEffectGoesToTheWindowThatClickedEvenIfAnotherClaimsTheTab() async throws {
        let source = FakeSource()
        source.answer = .success(PanelTabModelTests.view(try PanelTabModelTests.listTree()))
        let clicked = Effects(), other = Effects()
        let model = await started(source, effects: clicked)
        source.holdsActs = true
        source.actResult = .success(PanelActed(effect: .copy("mine")))
        model.run(try #require(model.row("b")?.actions?.first), id: "panel-action-b-0", rows: nil)
        await waitUntil { source.heldActs.count == 1 }
        model.effects = other
        source.resumeActs()
        await waitUntil { clicked.copied == ["mine"] }
        #expect(other.copied.isEmpty)
        await model.stop()
    }
}

