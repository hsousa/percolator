import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct IconPickerModelTests {
    @Test func initialTabFollowsValue() {
        #expect(IconPickerModel(display: .symbol("star")).tab == .symbol)
        #expect(IconPickerModel(display: .image("icon.png")).tab == .image)
        #expect(IconPickerModel(display: .none).tab == .symbol)
    }

    @Test func importErrorMessages() {
        let large = IconPickerModel.message(for: SettingsModel.IconImportError.tooLarge)
        let type = IconPickerModel.message(for: SettingsModel.IconImportError.unsupportedType)
        #expect(large.contains("1 MB"))
        #expect(!type.isEmpty)
        #expect(large != type)
    }

    @Test func otherErrorsUseDescription() {
        struct Boom: LocalizedError { var errorDescription: String? { "boom" } }
        #expect(IconPickerModel.message(for: Boom()) == "boom")
    }

    @Test func scopeActionTargetsSharedOnlyWhenSharedScope() {
        let shared = ProjectSettings(
            entries: [.icon: ProjectSettingEntry(shared: .icon(.symbol("a")))], sharedAvailable: true)
        #expect(IconPickerModel.scopeAction(for: SettingScope(settings: shared, key: .icon)) == .useShared)
        #expect(IconPickerModel.scopeAction(for: SettingScope(settings: nil, key: .icon)) == .useUser)
    }

    @Test func overrideScopeWritesUser() {
        let entry = ProjectSettingEntry(user: .icon(.symbol("bolt")), shared: .icon(.symbol("a")))
        let settings = ProjectSettings(entries: [.icon: entry], sharedAvailable: true)
        let scope = SettingScope(settings: settings, key: .icon)
        #expect(scope.kind == .override)
        #expect(IconPickerModel.scopeAction(for: scope) == .useUser)
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1))) struct IconPickerFlowTests {
    struct Boom: Error {}

    @Test func successDismissesAndClearsError() async {
        let flow = IconPickerFlow()
        flow.isPresented = true
        flow.chosenTab = .image
        _ = await flow.run { throw Boom() }
        #expect(flow.errorText != nil)
        let outcome = await flow.run {}
        #expect(outcome == .succeeded)
        #expect(!flow.isPresented)
        #expect(flow.errorText == nil)
        #expect(flow.chosenTab == nil)
        #expect(!flow.isWorking)
    }

    @Test func failureKeepsErrorReopensAndKeepsTab() async {
        let flow = IconPickerFlow()
        flow.chosenTab = .image
        let outcome = await flow.run { throw SettingsModel.IconImportError.tooLarge }
        #expect(outcome == .failed)
        #expect(flow.isPresented)
        #expect(flow.chosenTab == .image)
        #expect(flow.errorText == IconPickerModel.message(for: SettingsModel.IconImportError.tooLarge))
        #expect(!flow.isWorking)
    }

    @Test func secondRunWhileWorkingIsIgnored() async {
        let flow = IconPickerFlow()
        let first = Task { @MainActor in
            await flow.run { try await Task.sleep(for: .milliseconds(200)) }
        }
        while !flow.isWorking { await Task.yield() }
        let second = await flow.run {}
        #expect(second == .ignored)
        #expect(await first.value == .succeeded)
    }

    @Test func clearErrorResets() async {
        let flow = IconPickerFlow()
        _ = await flow.run { throw Boom() }
        flow.clearError()
        #expect(flow.errorText == nil)
    }
}

/// The Search tab (#133 amendment): candidate search state, pick routing per kind and scope.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct IconPickerSearchTests {
    struct Boom: LocalizedError { var errorDescription: String? { "boom" } }

    @MainActor final class FakeStore: IconPickerStore {
        enum Call: Equatable {
            case candidates
            case importBundle(String)
            case setIcon(ProjectIcon, SettingScopeAction)
        }
        var calls: [Call] = []
        var candidates: Result<[IconCandidate], any Error> = .success([])
        var importResult: Result<String, any Error> = .success(".percolator/icon.png")
        var setFails = false
        var gate: AsyncStream<Void>?

        func projectIconCandidates(_ id: ProjectID) async throws -> [IconCandidate] {
            calls.append(.candidates)
            if let gate { for await _ in gate { break } }
            return try candidates.get()
        }

        func importProjectIcon(_ id: ProjectID, sourcePath: String) async throws -> String {
            calls.append(.importBundle(sourcePath))
            return try importResult.get()
        }

        func setIcon(_ icon: ProjectIcon, project: ProjectID, scope: SettingScopeAction) async throws {
            calls.append(.setIcon(icon, scope))
            if setFails { throw Boom() }
        }
    }

    private let project = Fixtures.project().id
    private static let logo = IconCandidate(path: "resources/logo.png", kind: .file, token: "t1")
    private static let bundle = IconCandidate(path: "resources/App.icon", kind: .iconComposer, token: "t2")

    @Test func searchStartsIdle() {
        #expect(IconPickerFlow().searchState == .idle)
    }

    @Test func searchListsCandidates() async {
        let flow = IconPickerFlow()
        let store = FakeStore()
        store.candidates = .success([Self.logo, Self.bundle])
        #expect(await flow.search(project, store: store) == .succeeded)
        #expect(flow.searchState == .results([Self.logo, Self.bundle]))
    }

    @Test func noCandidatesIsEmpty() async {
        let flow = IconPickerFlow()
        #expect(await flow.search(project, store: FakeStore()) == .succeeded)
        #expect(flow.searchState == .empty)
    }

    @Test func aFailedSearchKeepsTheMessageAndCanBeRetried() async {
        let flow = IconPickerFlow()
        let store = FakeStore()
        store.candidates = .failure(Boom())
        #expect(await flow.search(project, store: store) == .failed)
        #expect(flow.searchState == .failed("boom"))
        store.candidates = .success([Self.logo])
        #expect(await flow.search(project, store: store) == .succeeded)
        #expect(flow.searchState == .results([Self.logo]))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondSearchWhileSearchingIsIgnored() async {
        let flow = IconPickerFlow()
        let store = FakeStore()
        let gate = AsyncStream<Void>.makeStream()
        store.gate = gate.stream
        store.candidates = .success([Self.logo])
        let first = Task { @MainActor in await flow.search(project, store: store) }
        await waitUntil { flow.searchState == .searching }
        #expect(await flow.search(project, store: store) == .ignored)
        gate.continuation.yield()
        #expect(await first.value == .succeeded)
        #expect(store.calls == [.candidates])
    }

    @Test func pickingAFlatCandidateStoresItsPath() async {
        for kind in [IconCandidateKind.file, .xcodeAppIcon, .android, .web] {
            let flow = IconPickerFlow()
            flow.isPresented = true
            let store = FakeStore()
            let candidate = IconCandidate(path: "a/icon.png", kind: kind, token: "t")
            #expect(await flow.pick(candidate, project: project, scope: .useShared, store: store) == .succeeded)
            #expect(store.calls == [.setIcon(.image("a/icon.png"), .useShared)])
            #expect(!flow.isPresented)
        }
    }

    @Test func pickingABundleImportsThenStoresTheReturnedPath() async {
        let flow = IconPickerFlow()
        let store = FakeStore()
        #expect(await flow.pick(Self.bundle, project: project, scope: .useUser, store: store) == .succeeded)
        #expect(store.calls == [.importBundle("resources/App.icon"), .setIcon(.image(".percolator/icon.png"), .useUser)])
    }

    @Test func aFailedBundleImportSetsNothingAndShowsTheError() async {
        let flow = IconPickerFlow()
        let store = FakeStore()
        store.importResult = .failure(Boom())
        #expect(await flow.pick(Self.bundle, project: project, scope: .useUser, store: store) == .failed)
        #expect(store.calls == [.importBundle("resources/App.icon")])
        #expect(flow.errorText == "boom")
        #expect(flow.isPresented)
    }

    @Test func aFailedSetShowsTheErrorAndKeepsTheResults() async {
        let flow = IconPickerFlow()
        let store = FakeStore()
        store.candidates = .success([Self.logo])
        await flow.search(project, store: store)
        store.setFails = true
        #expect(await flow.pick(Self.logo, project: project, scope: .useUser, store: store) == .failed)
        #expect(flow.errorText == "boom")
        #expect(flow.searchState == .results([Self.logo]))
    }

    @Test func aSuccessfulPickResetsTheSearch() async {
        let flow = IconPickerFlow()
        let store = FakeStore()
        store.candidates = .success([Self.logo])
        await flow.search(project, store: store)
        #expect(await flow.pick(Self.logo, project: project, scope: .useUser, store: store) == .succeeded)
        #expect(flow.searchState == .idle)
    }

    @Test func dismissingResetsTheSearch() async {
        let flow = IconPickerFlow()
        let store = FakeStore()
        store.candidates = .success([Self.logo])
        flow.isPresented = true
        await flow.search(project, store: store)
        flow.isPresented = false
        #expect(flow.searchState == .idle)
    }

    @Test(.timeLimit(.minutes(1))) func aSearchAnsweringAfterAResetIsDropped() async {
        let flow = IconPickerFlow()
        flow.isPresented = true
        let store = FakeStore()
        store.candidates = .success([Self.logo])
        let gate = AsyncStream<Void>.makeStream()
        store.gate = gate.stream
        let search = Task { @MainActor in await flow.search(project, store: store) }
        await waitUntil { flow.searchState == .searching }
        flow.isPresented = false
        gate.continuation.yield()
        _ = await search.value
        #expect(flow.searchState == .idle)
    }

    @Test func routingPerKind() {
        #expect(IconPickerModel.route(for: Self.logo) == .store("resources/logo.png"))
        #expect(IconPickerModel.route(for: Self.bundle) == .render("resources/App.icon"))
    }

    @Test func theCurrentImageMarksItsCandidate() {
        let settings = ProjectSettings(entries: [.icon: ProjectSettingEntry(user: .icon(.image("resources/logo.png")))])
        #expect(IconPickerModel.isCurrent(Self.logo, settings: settings))
        #expect(!IconPickerModel.isCurrent(Self.bundle, settings: settings))
        let symbol = ProjectSettings(entries: [.icon: ProjectSettingEntry(user: .icon(.symbol("logo")))])
        #expect(!IconPickerModel.isCurrent(Self.logo, settings: symbol))
        #expect(!IconPickerModel.isCurrent(Self.logo, settings: nil))
    }

    @Test func candidateLabelsAreFileNameAndKind() {
        #expect(IconPickerModel.fileName(of: Self.logo) == "logo.png")
        #expect(IconPickerModel.fileName(of: Self.bundle) == "App.icon")
        let kinds = [IconCandidateKind.xcodeAppIcon, .iconComposer, .android, .web, .file].map(IconPickerModel.kindText)
        #expect(Set(kinds).count == kinds.count)
        #expect(!kinds.contains(""))
    }

    @Test func searchHasItsOwnTab() {
        #expect(IconPickerModel.Tab.allCases == [.symbol, .image, .search])
    }
}
