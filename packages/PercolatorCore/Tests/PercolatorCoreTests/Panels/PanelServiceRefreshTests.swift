import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Panel tabs refreshing on their own (#1418, ADR 0050), end to end through `PanelService` on a `ManualClock`: the
/// manifest's timer (`refresh` event), a failed run keeping the timer, background triggers during a run waiting for it,
/// watched paths, session events, hidden tabs going stale, a `stale` tree's one more run, the host's override, and a closed tab stopping.
@Suite(.timeLimit(.minutes(1))) struct PanelServiceRefreshTests {
    struct Rig {
        let f: ManagerFixture
        let handler: RequestHandler
        let panels: PanelService
        let watching: FakeWatching
        let clock: ManualClock
        let session: Session
        let data: URL

        static func make() async throws -> Rig {
            let f = try await ManagerFixture.make()
            let session = try await f.rootSession(named: "mine")
            let data = f.temp.url.appending(path: "panel-data", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            let watching = FakeWatching()
            let clock = ManualClock()
            let panels = PanelService(
                store: f.store, catalog: PanelCatalog(bundled: nil, host: f.paths.panels), origins: f.paths.panelOrigins,
                runner: PanelRunner(environment: PanelFake.environment(data)), hostID: ManagerFixture.host, watching: watching,
                clock: clock, coalesce: .zero)
            let handler = RequestHandler(
                manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
                panels: panels)
            return Rig(f: f, handler: handler, panels: panels, watching: watching, clock: clock, session: session, data: data)
        }

        /// A host panel `prs` whose `panel.json` carries `refresh`, opened and run once.
        func open(refresh: String, extra: String = "") async throws -> PanelTab {
            let folder = f.paths.panels.appending(path: "prs", directoryHint: .isDirectory)
            try PanelFake.install(at: folder, manifest: #"{"panelAPI":1,"capabilities":[],"title":"P","run":"./run","refresh":\#(refresh)\#(extra)}"#)
            try PanelFake.write(PanelFake.tree("One"), "out.json", in: data)
            let before = runs
            let response = await handler.handle(.panelOpen(PanelOpenParams(sessionID: session.id, panel: "prs")))
            guard case .panelTab(let tab) = response else { throw PanelServiceTests.Unexpected(response: response) }
            _ = try await view(tab) { $0.tree != nil && !$0.running }
            #expect(await waitFor { PanelFake.runs(in: data) == before + 1 })
            return tab
        }

        func view(_ tab: PanelTab, where condition: @escaping (PanelView) -> Bool) async throws -> PanelView {
            var last: PanelView?
            _ = try await waitFor {
                last = try await panels.view(of: PanelTabTarget(sessionID: session.id, tabID: tab.id))
                return last.map(condition) ?? false
            }
            return try #require(last)
        }

        var runs: Int { PanelFake.runs(in: data) }

        func lastEventKind() throws -> JSONValue? {
            try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: data.appending(path: "seen.json")))["event"]?["kind"]
        }

        /// Waits until the tab's run is over and its timer armed again, then advances past it.
        func fireTimer(_ tab: PanelTab, after gap: Duration) async throws {
            #expect(await waitFor { await panels.armedGap(of: tab.id) == gap })
            await clock.waitForSleeper(dueWithin: gap)
            clock.advance(by: gap)
        }

        var canonicalRepo: String {
            realpath(f.repo.path, nil).map { defer { free($0) }; return String(cString: $0) } ?? f.repo.path
        }
    }

    @Test func theTimerRerunsWithARefreshEventAndAFailureKeepsTheTreeAndTheTimer() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: "60")
        try PanelFake.write("1", "status", in: rig.data)
        try await rig.fireTimer(tab, after: .seconds(60))
        let failed = try await rig.view(tab) { $0.error != nil && !$0.running }
        #expect(PanelFake.title(failed.tree) == "One" && failed.error?.exitCode == 1 && rig.runs == 2)
        #expect(try rig.lastEventKind() == .string("refresh"))

        try FileManager.default.removeItem(at: rig.data.appending(path: "status"))
        try PanelFake.write(PanelFake.tree("Two"), "out.json", in: rig.data)
        // Hidden (no client shows it): the next gap doubled.
        try await rig.fireTimer(tab, after: .seconds(120))
        let fixed = try await rig.view(tab) { PanelFake.title($0.tree) == "Two" && !$0.running }
        #expect(fixed.error == nil)
    }

    @Test func aPanelWithoutRefreshOrPausedArmsNoTimer() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: "null")
        #expect(await rig.panels.armedGap(of: tab.id) == nil)
        let paused = try await Rig.make()
        defer { paused.f.temp.remove() }
        let pausedTab = try await paused.open(refresh: #"{"every":60,"hidden":"paused"}"#)
        #expect(await paused.panels.armedGap(of: pausedTab.id) == nil)
    }

    @Test func aBackgroundRefreshDuringARunWaitsForItAndRunsOnce() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: #"{"on":["git"],"hidden":"always"}"#, extra: #","timeout":1"#)
        try PanelFake.write("", "hang", in: rig.data)
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: .state)
        #expect(await waitFor { rig.runs == 2 })
        var session = rig.session
        await rig.panels.sessionChanged(session)
        for branch in ["a", "b", "c"] {
            session.git = GitSummary(branch: branch)
            await rig.panels.sessionChanged(session)
        }
        try FileManager.default.removeItem(at: rig.data.appending(path: "hang"))
        // The hung run times out (it isn't cancelled by the refreshes), then exactly one more run.
        #expect(await waitFor { rig.runs == 3 })
        _ = try await rig.view(tab) { !$0.running && $0.error == nil }
        #expect(try rig.lastEventKind() == .string("refresh"))
        #expect(await staysFalse(for: .milliseconds(300)) { rig.runs > 3 })
    }

    // MARK: - Stale trees (#1655)

    private static let stale = #"{"panelAPI":1,"stale":true,"body":{"kind":"empty","title":"Old"}}"#

    private func kinds(_ rig: Rig) -> [String] { PanelFake.events(in: rig.data).compactMap { $0["kind"]?.stringValue } }

    @Test(arguments: [PanelService.Trigger.open, .state, .reload])
    func aStaleTreeShowsAndRunsOnceMoreAsARefresh(trigger: PanelService.Trigger) async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: "null")
        // Every run prints it: the refresh doesn't ask for another.
        try PanelFake.write(Self.stale, "out.json", in: rig.data)
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: trigger)
        #expect(await waitFor { rig.runs == 3 })
        let view = try await rig.view(tab) { PanelFake.title($0.tree) == "Old" && !$0.running }
        #expect(view.tree?.stale == nil && view.error == nil)
        #expect(kinds(rig).last == "refresh")
        #expect(await staysFalse(for: .milliseconds(300)) { rig.runs > 3 })
    }

    @Test func aFailedRunAfterAStaleTreeKeepsItAndIsNotRepeated() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: "null", extra: #","timeout":1"#)
        try PanelFake.write(Self.stale, "out.json", in: rig.data)
        try PanelFake.write("", "hang-refresh", in: rig.data)
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: .state)
        let failed = try await rig.view(tab) { $0.error != nil && !$0.running }
        #expect(PanelFake.title(failed.tree) == "Old" && rig.runs == 3)
        #expect(await staysFalse(for: .milliseconds(300)) { rig.runs > 3 })
    }

    /// The old list is on screen and its refresh is running when the person types a filter: the filter's run takes over, and the
    /// refresh still follows it.
    @Test func aRunThatTakesOverTheRefreshIsFollowedByIt() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: "null")
        let target = PanelTabTarget(sessionID: rig.session.id, tabID: tab.id)
        try PanelFake.write(Self.stale, "out.json", in: rig.data)
        try PanelFake.write("", "hang-refresh", in: rig.data)
        await rig.panels.rerun(target, trigger: .state)
        #expect(await waitFor { rig.runs == 3 })
        try PanelFake.write(PanelFake.tree("Filtered"), "out.json", in: rig.data)
        try FileManager.default.removeItem(at: rig.data.appending(path: "hang-refresh"))
        await rig.panels.rerun(target, trigger: .state)
        #expect(await waitFor { rig.runs == 5 })
        _ = try await rig.view(tab) { PanelFake.title($0.tree) == "Filtered" && !$0.running }
        #expect(kinds(rig) == ["open", "state", "refresh", "state", "refresh"])
        // Done: a later filter runs alone.
        await rig.panels.rerun(target, trigger: .state)
        #expect(await waitFor { rig.runs == 6 })
        #expect(await staysFalse(for: .milliseconds(300)) { rig.runs > 6 })
    }

    @Test func aDetailLoadedDuringTheRefreshIsFollowedByIt() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: "null")
        let target = PanelTabTarget(sessionID: rig.session.id, tabID: tab.id)
        let row = #""body":{"kind":"list","selection":"single","sections":[{"id":"s","rows":[{"id":"r","title":"R","lazyDetail":true}]}]}"#
        try PanelFake.write(#"{"panelAPI":1,"stale":true,\#(row)}"#, "out.json", in: rig.data)
        try PanelFake.write("", "hang-refresh", in: rig.data)
        await rig.panels.rerun(target, trigger: .open)
        #expect(await waitFor { rig.runs == 3 })
        try FileManager.default.removeItem(at: rig.data.appending(path: "hang-refresh"))
        let answer = await rig.handler.handle(.panelAct(PanelActParams(sessionID: rig.session.id, tabID: tab.id, input: .detail(row: "r"), key: "k")))
        if case .failure(let error) = answer { Issue.record("\(error)") }
        #expect(await waitFor { kinds(rig) == ["open", "open", "refresh", "detail", "refresh"] })
    }

    /// A click's own tree may ask too, but never a detail Percolator loads again by itself after a refresh: that would go round.
    @Test func aStaleAnswerToAClickRefreshesAndOneToAReloadedDetailDoesnt() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: "null")
        let row = #""body":{"kind":"list","selection":"single","sections":[{"id":"s","rows":[{"id":"r","title":"R","lazyDetail":true}]}]}"#
        try PanelFake.write(#"{"panelAPI":1,\#(row)}"#, "out.json", in: rig.data)
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: .state)
        #expect(await waitFor { kinds(rig) == ["open", "state"] })
        _ = try await rig.view(tab) { !$0.running && PanelFake.title($0.tree) == nil }
        try PanelFake.write(#"{"panelAPI":1,"stale":true,\#(row)}"#, "callback.json", in: rig.data)
        func act(_ input: PanelUserInput) async {
            let answer = await rig.handler.handle(.panelAct(PanelActParams(sessionID: rig.session.id, tabID: tab.id, input: input, key: "k")))
            if case .failure(let error) = answer { Issue.record("\(error)") }
        }
        await act(.detail(row: "r"))
        #expect(await waitFor { kinds(rig) == ["open", "state", "detail", "refresh"] })
        _ = try await rig.view(tab) { !$0.running }
        await act(.reloadDetail(row: "r"))
        #expect(await staysFalse(for: .milliseconds(300)) { kinds(rig).count > 5 })
    }

    @Test func closingTheTabEndsTheRefreshAStaleTreeAskedFor() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: "null", extra: #","timeout":1"#)
        try PanelFake.write(Self.stale, "out.json", in: rig.data)
        try PanelFake.write("", "hang-refresh", in: rig.data)
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: .open)
        #expect(await waitFor { rig.runs == 3 })
        _ = await rig.handler.handle(.layoutApply(LayoutApplyParams(sessionID: rig.session.id, ops: [.closeTab(.panel(tab.id))])))
        #expect(await staysFalse(for: .milliseconds(300)) { rig.runs > 3 })
    }

    @Test func aChangeUnderAWatchedPathReruns() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: #"{"watch":["docs"],"hidden":"always"}"#)
        #expect(await rig.panels.watchesPaths(of: tab.id))
        let root = URL(fileURLWithPath: rig.canonicalRepo, isDirectory: true)
        #expect(rig.watching.fire(path: rig.canonicalRepo + "/src/main.swift", in: root) == 0)
        #expect(rig.watching.fire(path: rig.canonicalRepo + "/docsy/x", in: root) == 0)
        #expect(rig.watching.fire(path: rig.canonicalRepo + "/docs/a/b.md", in: root) == 1)
        #expect(await waitFor { rig.runs == 2 })
        #expect(try rig.lastEventKind() == .string("refresh"))

        // Closing the tab stops the watch.
        let stopped = rig.watching.stopped
        let close = LayoutApplyParams(sessionID: rig.session.id, ops: [.closeTab(.panel(tab.id))])
        _ = await rig.handler.handle(.layoutApply(close))
        #expect(await waitFor { rig.watching.stopped > stopped })
        #expect(rig.watching.fire(path: rig.canonicalRepo + "/docs/a.md", in: root) == 0)
    }

    @Test func gitAndAgentEventsRerunOnlyPanelsListeningToThem() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: #"{"on":["agent"],"hidden":"always"}"#)
        var session = rig.session
        await rig.panels.sessionChanged(session)
        session.git = GitSummary(branch: "other")
        await rig.panels.sessionChanged(session)
        #expect(await staysFalse(for: .milliseconds(200)) { rig.runs > 1 })

        var agent = try #require(session.agents.first)
        agent.turn = .running
        session.agents = [agent]
        await rig.panels.sessionChanged(session)
        #expect(await staysFalse(for: .milliseconds(100)) { rig.runs > 1 })
        agent.turn = nil
        session.agents = [agent]
        await rig.panels.sessionChanged(session)
        #expect(await waitFor { rig.runs == 2 })
        _ = tab
    }

    @Test func theFirstChangeAfterOpeningRerunsAndClosingForgetsTheSession() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: #"{"on":["git"],"hidden":"always"}"#)
        // Recorded when the tab first ran: the very first upsert after it is a change.
        var session = try #require(await rig.f.store.session(rig.session.id))
        session.git = GitSummary(branch: "first", dirtyFiles: 41)
        await rig.panels.sessionChanged(session)
        #expect(await waitFor { rig.runs == 2 })

        _ = await rig.handler.handle(.layoutApply(LayoutApplyParams(sessionID: rig.session.id, ops: [.closeTab(.panel(tab.id))])))
        session.git = GitSummary(branch: "closed", dirtyFiles: 42)
        await rig.panels.sessionChanged(session) // no tab: not followed
        #expect(await staysFalse(for: .milliseconds(200)) { rig.runs > 2 })
        _ = try await rig.open(refresh: #"{"on":["git"],"hidden":"always"}"#)
        session.git = GitSummary(branch: "reopened", dirtyFiles: 43)
        await rig.panels.sessionChanged(session)
        #expect(await waitFor { rig.runs == 4 })
    }

    @Test func anOverrideSetDuringARunHoldsAfterIt() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: "60", extra: #","timeout":1"#)
        // The view shows the tree before the run's end re-plans the timer (`setFacets` suspends in between).
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(60) })
        try PanelFake.write("", "hang", in: rig.data)
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: .state)
        #expect(await waitFor { rig.runs == 2 })
        await rig.panels.setOverrides(["prs": .paused])
        // The hung run times out; its end must not re-arm what the override paused.
        _ = try await rig.view(tab) { $0.error != nil && !$0.running }
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == nil })
        #expect(await staysFalse(for: .milliseconds(200)) { await rig.panels.armedGap(of: tab.id) != nil })
    }

    @Test func aHiddenBackoffTabGoesStaleAndShowingItRuns() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open(refresh: #"{"on":["git"]}"#)
        var session = rig.session
        await rig.panels.sessionChanged(session)
        session.git = GitSummary(branch: "other")
        await rig.panels.sessionChanged(session)
        #expect(await staysFalse(for: .milliseconds(200)) { rig.runs > 1 })
        await rig.panels.setVisible([tab.id])
        #expect(await waitFor { rig.runs == 2 })
    }

    @Test func theHostOverrideWinsOverTheManifestAndFollowsTheHub() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let visibility = SessionVisibility()
        await rig.panels.start(visibility: visibility, hub: rig.f.hub)
        let tab = try await rig.open(refresh: #"{"every":60,"hidden":"paused"}"#)
        #expect(await rig.panels.armedGap(of: tab.id) == nil)

        var settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, panelRefresh: ["prs": .always])
        await rig.f.store.setHostSettings(settings)
        try await rig.fireTimer(tab, after: .seconds(60))
        #expect(await waitFor { rig.runs == 2 })

        settings.panelRefresh = ["prs": .paused]
        await rig.f.store.setHostSettings(settings)
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == nil })
        await rig.panels.stop()
    }

    @Test func theShownTabsFollowTheConnections() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let visibility = SessionVisibility()
        await rig.panels.start(visibility: visibility, hub: rig.f.hub)
        let tab = try await rig.open(refresh: "60")
        try await rig.fireTimer(tab, after: .seconds(60))
        #expect(await waitFor { rig.runs == 2 })
        _ = try await rig.view(tab) { !$0.running }
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(120) })
        rig.clock.advance(by: .seconds(90))
        visibility.set([rig.session.id], panelTabs: [tab.id], for: UUID())
        #expect(await waitFor { rig.runs == 3 })
        #expect(await waitFor { await rig.panels.armedGap(of: tab.id) == .seconds(60) })
        await rig.panels.stop()
    }
}
