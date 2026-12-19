import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// `PanelTabModel.showsRunProgress` (#1487): a run the person caused (a toolbar change, Refresh, Retry) shows while it
/// goes; a background run never does, and the person's run ends with its finished view or a refused request.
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
        #expect(!model.showsRunProgress)
    }

    @Test func refreshShowsWhileItsRunGoesAndNotForTheNextBackgroundRun() async throws {
        let source = FakeSource()
        let model = try await started(source)
        model.refresh()
        await waitUntil { source.refreshes == 1 }
        #expect(!model.showsRunProgress, "nothing runs yet")
        await show(try Self.view(running: true), on: model, from: source)
        #expect(model.showsRunProgress)
        await show(try Self.view(at: 2), on: model, from: source)
        #expect(!model.showsRunProgress)
        await show(try Self.view(at: 2, running: true), on: model, from: source)
        #expect(!model.showsRunProgress)
    }

    @Test func aToolbarChangeShowsUntilItsRunFailsKeepingTheTree() async throws {
        let source = FakeSource()
        let model = try await started(source)
        model.setValue(.bool(true), for: "mine", debounced: false)
        await waitUntil { source.states.count == 1 }
        await show(try Self.view(running: true), on: model, from: source)
        #expect(model.showsRunProgress)
        // Same tree and time: only the run's end tells it apart.
        await show(try Self.view(error: PanelRunError(message: "boom", at: Date(timeIntervalSince1970: 5))), on: model, from: source)
        #expect(!model.showsRunProgress)
        await show(try Self.view(running: true, error: PanelRunError(message: "boom", at: Date(timeIntervalSince1970: 5))), on: model, from: source)
        #expect(!model.showsRunProgress)
    }

    /// A fast run's running view can be coalesced away: its new tree alone ends it.
    @Test func aNewTreeEndsTheRunWhenItsRunningViewNeverCame() async throws {
        let source = FakeSource()
        let model = try await started(source)
        model.refresh()
        await waitUntil { source.refreshes == 1 }
        await show(try Self.view(at: 2), on: model, from: source)
        await show(try Self.view(at: 2, running: true), on: model, from: source)
        #expect(!model.showsRunProgress)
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
        #expect(!model.showsRunProgress)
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
        #expect(!model.showsRunProgress)
        await show(try Self.view(), on: model, from: source)
        await clock.waitForSleepers()
        clock.advance(by: PanelTabModel.searchDebounce)
        await waitUntil { source.states.count == 1 }
        await show(try Self.view(running: true), on: model, from: source)
        #expect(model.showsRunProgress)
    }
}
