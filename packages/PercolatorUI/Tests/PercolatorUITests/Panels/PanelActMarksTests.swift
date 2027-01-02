import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A click's marks and words on this device (#1424): which failed click a row or tile shows, the ids a click's progress is
/// keyed by, the project pick's words, and copy/show reaching the window's actions.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelActMarksTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let tab = PanelTabID(host: HostID(rawValue: "h"), local: "pn")

    @MainActor final class Source: PanelTabSource {
        let view: PanelView
        init(_ view: PanelView) { self.view = view }
        var linkGeneration: Int { 0 }
        var projects: [Project] { [] }
        func supports(method: String) -> Bool { true }
        var reloadsPanelDetails: Bool { true }
        func session(_ id: SessionID) -> Session? { nil }
        func panelViews() -> AsyncStream<PanelView> { AsyncStream { _ in } }
        func panelView(session: SessionID, tab: PanelTabID) async throws -> PanelView { view }
        func setPanelState(session: SessionID, tab: PanelTabID, state: [String: JSONValue]) async throws {}
        func setPanelColumns(session: SessionID, tab: PanelTabID, table: String, columns: PanelTableColumns?) async throws {}
        func actInPanel(session: SessionID, tab: PanelTabID, input: PanelUserInput, key: String?) async throws -> PanelActed {
            PanelActed()
        }
        func trustPanel(session: SessionID, panel: String, hash: String) async throws {}
        func refreshPanel(session: SessionID, tab: PanelTabID) async throws {}
        func panelImage(session: SessionID, tab: PanelTabID, url: String) async throws -> PanelImage { PanelImage(state: .failed) }
        func setPanelImageHost(session: SessionID, tab: PanelTabID, host: String, allowed: Bool) async throws {}
    }

    private func model(acts: [String: PanelActState]) async -> PanelTabModel {
        var view = PanelView(sessionID: Self.session, tabID: Self.tab)
        view.acts = acts
        let model = PanelTabModel(key: PanelTabKey(session: Self.session, tab: Self.tab), source: Source(view))
        model.start()
        _ = await waitUntil { model.view != nil }
        return model
    }

    /// #1566: a detail's buttons share their ids with every other item's, so their marks go by the item too.
    @Test func aDetailButtonsMarkIsItsOwnItems() async {
        let id = PanelIDs.detailAction(0)
        #expect(PanelIDs.actKey(id, owner: nil) == id)
        let model = await model(acts: [PanelIDs.actKey(id, owner: "a"): .running])
        #expect(model.isBusy(PanelIDs.actKey(id, owner: "a")))
        #expect(!model.isBusy(PanelIDs.actKey(id, owner: "b")) && !model.isBusy(id))
        await model.stop()
    }

    @Test func aRowOrTileMarksItsCheckElseItsCardElseItsFirstFailedAction() async {
        let model = await model(acts: [
            "panel-check-a": .failed("check"), "panel-action-a-1": .failed("action"),
            "panel-card-b": .failed("move"), "panel-action-b-0": .failed("first"),
            "panel-action-c-0": .running, "panel-action-c-2": .failed("third"),
        ])
        #expect(PanelActMarks.failure(of: "a", actions: 2, in: model) == "check")
        #expect(PanelActMarks.failure(of: "b", actions: 1, in: model) == "move")
        #expect(PanelActMarks.failure(of: "c", actions: 3, in: model) == "third")
        // An action past the row's count (a newer tree dropped it) marks nothing.
        #expect(PanelActMarks.failure(of: "c", actions: 2, in: model) == nil)
        #expect(PanelActMarks.failure(of: "d", actions: 1, in: model) == nil)
        await model.stop()
    }

    @Test func checksCardsAndFormsAreKeyedByTheirIds() {
        #expect(PanelIDs.check("r") == PanelTabModel.checkKey("r"))
        #expect(PanelIDs.card("c") == PanelTabModel.cardKey("c"))
        #expect(PanelIDs.form("f") == PanelTabModel.formKey("f"))
    }

    @Test func aPickNamesTheRemoteAndForNoneSaysWhatToDo() {
        let several = PanelProjectPick(
            token: "t", remote: "git@github.com:owner/repo.git",
            projects: [ProjectID(host: HostID(rawValue: "h"), local: "p")], key: nil)
        #expect(PanelPickText.title(several) == "Open owner/repo in…")
        #expect(PanelPickText.message(several, canAdd: true) == nil)
        let none = PanelProjectPick(token: "t", remote: "not a remote", projects: [], key: nil)
        #expect(PanelPickText.title(none) == "No project holds not a remote")
        #expect(PanelPickText.message(none, canAdd: true)?.hasPrefix("Clone it or add it as a project") == true)
        #expect(PanelPickText.message(none, canAdd: false) == "Pick a project to use.")
    }

    @Test func copyAndShowReachTheWindowsActions() async throws {
        var copied: [String] = []
        var shown: [SessionID] = []
        var configured: [PanelTabKey] = []
        let actions = PanelHostActions(pasteboard: MessagePasteboard { copied.append($0) }, show: { shown.append($0) }, configure: { configured.append($0) })
        let model = await model(acts: [:])
        let runner = PanelActionRunner(model: model)
        runner.claim(actions)
        model.effects?.copy("main")
        model.effects?.show(session: Self.session)
        #expect(copied == ["main"] && shown == [Self.session])
        model.effects?.showSettings(of: model.key)
        #expect(configured == [model.key])
        // A window without actions drops them.
        runner.claim(nil)
        #expect(model.effects == nil)

        // Two windows: the one that last appeared or became active takes the clicks; one going away releases only its own.
        let other = PanelActionRunner(model: model)
        runner.claim(actions)
        other.claim(PanelHostActions(pasteboard: MessagePasteboard { _ in }, show: { _ in }))
        runner.activated()
        #expect(model.effects === runner.effects)
        other.release()
        #expect(model.effects === runner.effects)
        runner.release()
        #expect(model.effects == nil)

        // A click (straight away, or once confirmed) takes the clicks' effects to its window.
        let decoder = PercolatorJSON.decoder()
        let go = try decoder.decode(PanelAction.self, from: Data(#"{"title":"Go","action":{"verb":"copy","text":"x"}}"#.utf8))
        runner.perform(go, id: "go", rows: nil)
        #expect(model.effects === runner.effects)
        model.effects = nil
        let sure = try decoder.decode(
            PanelAction.self, from: Data(#"{"title":"Go","confirm":{"title":"Sure?"},"action":{"verb":"copy","text":"x"}}"#.utf8))
        runner.perform(sure, id: "sure", rows: nil)
        let pending = try #require(runner.pending)
        runner.confirm(pending)
        #expect(model.effects === runner.effects)
        await model.stop()
    }

    @Test func aConfirmIsDestructiveByItsFieldElseByTheActionsStyle() throws {
        let decoder = PercolatorJSON.decoder()
        let plain = try decoder.decode(PanelAction.self, from: Data(#"{"title":"Go","action":{"verb":"copy","text":"x"}}"#.utf8))
        let destructive = try decoder.decode(
            PanelAction.self, from: Data(#"{"title":"Go","style":"destructive","action":{"verb":"copy","text":"x"}}"#.utf8))
        #expect(!PanelConfirm(title: "Sure?").isDestructive(for: plain))
        #expect(PanelConfirm(title: "Sure?").isDestructive(for: destructive))
        #expect(PanelConfirm(title: "Sure?", destructive: true).isDestructive(for: plain))
        #expect(!PanelConfirm(title: "Sure?", destructive: false).isDestructive(for: destructive))
    }
}
