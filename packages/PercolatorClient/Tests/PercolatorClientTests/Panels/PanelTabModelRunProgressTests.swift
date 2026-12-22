import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `PanelTabModel.isLoading` (#1487, #1539): the first load and a run the person caused (a toolbar change, Refresh, Retry)
/// show while they go; a background run over a tree never does, and the person's run ends with its finished view or a
/// refused request.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PanelTabModelRunProgressTests {
    typealias FakeSource = PanelTabModelTests.FakeSource

    private static func view(at seconds: TimeInterval = 1, running: Bool = false, error: PanelRunError? = nil) throws -> PanelView {
        var view = PanelTabModelTests.view(try PanelTabModelTests.listTree(), at: seconds, running: running)
        view.error = error
        return view
    }

    private func started(_ source: FakeSource) async throws -> PanelTabModel {
        source.answer = .success(try Self.view())
        let model = PanelTabModel(key: PanelTabModelTests.key, source: source, clock: ManualClock())
        model.start()
        await waitUntil { model.phase != .loading && source.streams == 1 }
        return model
    }

    private func show(_ view: PanelView, on model: PanelTabModel, from source: FakeSource) async {
        source.emit(view)
        await waitUntil { model.view == view }
    }

    @Test func aBackgroundRunNeverShows() async throws {
        let source = FakeSource()
        let model = try await started(source)
        await show(try Self.view(running: true), on: model, from: source)
        #expect(!model.isLoading)
    }

    @Test func refreshShowsWhileItsRunGoesAndNotForTheNextBackgroundRun() async throws {
        let source = FakeSource()
        let model = try await started(source)
        model.refresh()
        await waitUntil { source.refreshes == 1 }
        #expect(!model.isLoading, "nothing runs yet")
        await show(try Self.view(running: true), on: model, from: source)
        #expect(model.isLoading)
        await show(try Self.view(at: 2), on: model, from: source)
        #expect(!model.isLoading)
        await show(try Self.view(at: 2, running: true), on: model, from: source)
        #expect(!model.isLoading)
    }

    @Test func aToolbarChangeShowsUntilItsRunFailsKeepingTheTree() async throws {
        let source = FakeSource()
        let model = try await started(source)
        model.setValue(.bool(true), for: "mine", debounced: false)
        await waitUntil { source.states.count == 1 }
        await show(try Self.view(running: true), on: model, from: source)
        #expect(model.isLoading)
        // Same tree and time: only the run's end tells it apart.
        await show(try Self.view(error: PanelRunError(message: "boom", at: Date(timeIntervalSince1970: 5))), on: model, from: source)
        #expect(!model.isLoading)
        await show(try Self.view(running: true, error: PanelRunError(message: "boom", at: Date(timeIntervalSince1970: 5))), on: model, from: source)
        #expect(!model.isLoading)
    }

    /// A fast run's running view can be coalesced away: its new tree alone ends it.
    @Test func aNewTreeEndsTheRunWhenItsRunningViewNeverCame() async throws {
        let source = FakeSource()
        let model = try await started(source)
        model.refresh()
        await waitUntil { source.refreshes == 1 }
        await show(try Self.view(at: 2), on: model, from: source)
        await show(try Self.view(at: 2, running: true), on: model, from: source)
        #expect(!model.isLoading)
    }

    @Test func aRefusedRefreshOrStateChangeShowsNothing() async throws {
        let source = FakeSource()
        source.refreshResult = .failure(ProtocolError(code: .internalError, message: "no"))
        source.stateResult = .failure(ProtocolError(code: .internalError, message: "no"))
        let model = try await started(source)
        model.refresh()
        await waitUntil { model.actionError != nil }
        model.dismissActionError()
        model.setValue(.bool(true), for: "mine", debounced: false)
        await waitUntil { model.actionError != nil }
        await show(try Self.view(running: true), on: model, from: source)
        #expect(!model.isLoading)
    }

    /// The search waits for its debounce: nothing is asked (or shown) before it is sent.
    @Test func aDebouncedSearchShowsOnlyOnceSent() async throws {
        let source = FakeSource()
        let clock = ManualClock()
        source.answer = .success(try Self.view())
        let model = PanelTabModel(key: PanelTabModelTests.key, source: source, clock: clock)
        model.start()
        await waitUntil { model.phase != .loading && source.streams == 1 }
        model.setValue(.string("x"), for: "q", debounced: true)
        await show(try Self.view(running: true), on: model, from: source)
        #expect(!model.isLoading)
        await show(try Self.view(), on: model, from: source)
        await clock.waitForSleepers()
        clock.advance(by: PanelTabModel.searchDebounce)
        await waitUntil { source.states.count == 1 }
        await show(try Self.view(running: true), on: model, from: source)
        #expect(model.isLoading)
    }

    // MARK: First load (#1539)

    private static func empty(running: Bool = false) -> PanelView {
        PanelTabModelTests.view(nil, running: running)
    }

    @Test func theFirstLoadShowsUntilThereIsSomethingToShow() async throws {
        let source = FakeSource()
        source.answer = .success(Self.empty(running: true))
        let model = PanelTabModel(key: PanelTabModelTests.key, source: source, clock: ManualClock())
        model.start()
        #expect(model.isLoading, "no view yet")
        await waitUntil { model.phase == .live && source.streams == 1 }
        #expect(model.isLoading, "its first run goes")
        await show(try Self.view(), on: model, from: source)
        #expect(!model.isLoading)
    }

    @Test func aFailedFirstRunStopsShowingAndItsRetryShows() async throws {
        let source = FakeSource()
        let failure = PanelRunError(message: "boom", at: Date(timeIntervalSince1970: 5))
        var failed = Self.empty()
        failed.error = failure
        source.answer = .success(failed)
        let model = PanelTabModel(key: PanelTabModelTests.key, source: source, clock: ManualClock())
        model.start()
        await waitUntil { model.phase == .live && source.streams == 1 }
        #expect(!model.isLoading)
        failed.running = true
        await show(failed, on: model, from: source)
        #expect(!model.isLoading, "a background rerun of a failed panel")
        model.refresh()
        #expect(model.isLoading, "the person's Retry joins the run going")
    }

    @Test func aTabThatCannotRunNeverShows() async throws {
        var approval = Self.empty(running: true), problem = approval
        approval.approval = PanelApproval(panel: "p", path: "/p", hash: "h")
        problem.problem = .notFound
        for view in [approval, problem] {
            let source = FakeSource()
            source.answer = .success(view)
            let model = PanelTabModel(key: PanelTabModelTests.key, source: source, clock: ManualClock())
            model.start()
            await waitUntil { model.phase == .live }
            model.refresh()
            #expect(!model.isLoading)
        }
        let source = FakeSource()
        source.answer = .failure(ProtocolError(code: .notFound, message: "gone"))
        let gone = PanelTabModel(key: PanelTabModelTests.key, source: source, clock: ManualClock())
        gone.start()
        await waitUntil { gone.phase != .loading }
        #expect(!gone.isLoading)
    }

    /// What `PanelLoadingTabs` is told: each change once, and the end when the model stops mid-load.
    @Test func everyChangeIsReportedOnceAndStoppingEndsIt() async throws {
        let source = FakeSource()
        source.answer = .success(try Self.view())
        var reports: [Bool] = []
        let model = PanelTabModel(key: PanelTabModelTests.key, source: source, clock: ManualClock()) { reports.append($0) }
        model.start()
        await waitUntil { model.phase == .live && source.streams == 1 }
        #expect(reports == [true, false])
        model.refresh()
        await show(try Self.view(running: true), on: model, from: source)
        #expect(reports == [true, false, true])
        await model.stop()
        #expect(reports == [true, false, true, false])
    }

    /// The first view can't be fetched (the link dropped): nothing loads while it waits to ask again.
    @Test func aFirstViewThatCannotBeFetchedStopsShowing() async throws {
        let source = FakeSource()
        source.answer = .failure(ProtocolError(code: .internalError, message: "no link"))
        let clock = ManualClock()
        let model = PanelTabModel(key: PanelTabModelTests.key, source: source, clock: clock)
        model.start()
        await clock.waitForSleepers()
        #expect(model.phase == .loading && !model.isLoading)
        source.answer = .success(Self.empty(running: true))
        clock.advance(by: .seconds(60))
        await waitUntil { model.phase == .live }
        #expect(model.isLoading)
    }
}
