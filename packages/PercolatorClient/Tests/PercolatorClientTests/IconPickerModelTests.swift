import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct IconPickerModelTests {
    @Test func initialTabFollowsValue() {
        #expect(IconPickerModel(display: .symbol("star")).tab == .symbol)
        #expect(IconPickerModel(display: .image("icon.png")).tab == .image)
        #expect(IconPickerModel(display: .emoji("🚀")).tab == .emoji)
        #expect(IconPickerModel(display: .none).tab == .symbol)
        #expect([SpaceIcon.letter, .unknown, .symbol("star"), .emoji("🏡")].map { IconPickerModel(space: $0).tab } == [.letter, .letter, .symbol, .emoji])
    }

    @Test func anOlderDaemonIsOfferedNoEmoji() {
        #expect(IconPickerModel.spaceTabs(emoji: true) == [.letter, .symbol, .emoji])
        #expect(IconPickerModel.spaceTabs(emoji: false) == [.letter, .symbol])
        #expect(IconPickerModel.projectTabs(emoji: true) == [.symbol, .emoji, .image])
        #expect(IconPickerModel.projectTabs(emoji: false) == [.symbol, .image])
    }

    @Test func anImageTheSearchDidntFindIsShownFirst() {
        let own = ProjectSettings(resolvedIcon: .image(path: ".percolator/icon.png", token: "t"))
        let found = IconCandidate(path: "logo.png", kind: .web, token: "l")
        #expect(IconPickerModel.ownImage(own, found: [found]) == IconCandidate(path: ".percolator/icon.png", kind: .file, token: "t"))
        #expect(IconPickerModel.ownImage(ProjectSettings(resolvedIcon: .image(path: "logo.png", token: "l")), found: [found]) == nil)
        #expect(IconPickerModel.ownImage(ProjectSettings(resolvedIcon: .emoji("🚀")), found: [found]) == nil)
        #expect(IconPickerModel.ownImage(nil, found: []) == nil)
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

    @Test func successKeepsTheEditorOpenAndClearsTheError() async {
        let flow = IconPickerFlow()
        flow.isPresented = true
        flow.chosenTab = .image
        _ = await flow.run { throw Boom() }
        #expect(flow.errorText != nil)
        let outcome = await flow.run {}
        #expect(outcome == .succeeded)
        #expect(flow.isPresented)
        #expect(flow.errorText == nil)
        #expect(flow.chosenTab == .image)
        #expect(!flow.isWorking)
    }

    @Test func failureKeepsTheErrorAndTab() async {
        let flow = IconPickerFlow()
        flow.chosenTab = .image
        let outcome = await flow.run { throw SettingsModel.IconImportError.tooLarge }
        #expect(outcome == .failed)
        #expect(!flow.isPresented, "closed meanwhile: it isn't opened again")
        #expect(flow.chosenTab == .image)
        #expect(flow.errorText == IconPickerModel.message(for: SettingsModel.IconImportError.tooLarge))
        #expect(!flow.isWorking)
    }

    /// #1583: the editor stays open, so choices come faster than answers: each is sent, in order.
    @Test func choicesMadeWhileOneRunsAreSentInOrder() async {
        let flow = IconPickerFlow()
        let gate = AsyncStream<Void>.makeStream()
        var sent: [String] = []
        let first = Task { await flow.run { for await _ in gate.stream { break }; sent.append("blue") } }
        await waitUntil { flow.isWorking }
        let second = Task { await flow.run { sent.append("green") } }
        await Task.yield()
        #expect(sent.isEmpty)
        gate.continuation.yield()
        #expect(await first.value == .succeeded)
        #expect(await second.value == .succeeded)
        #expect(sent == ["blue", "green"])
        #expect(!flow.isWorking)
    }

    @Test func aChoiceOutlivesTheTaskThatAskedForIt() async {
        let flow = IconPickerFlow()
        let gate = AsyncStream<Void>.makeStream()
        var cancelled: Bool?
        let asking = Task { await flow.run { for await _ in gate.stream { break }; cancelled = Task.isCancelled } }
        await waitUntil { flow.isWorking }
        asking.cancel()
        gate.continuation.yield()
        #expect(await asking.value == .succeeded)
        #expect(cancelled == false)
    }

    @Test func failuresUseTheGivenWords() async {
        let flow = IconPickerFlow { _ in "Pair a host to do this." }
        _ = await flow.run { throw Boom() }
        #expect(flow.errorText == "Pair a host to do this.")
        _ = await flow.run { throw SettingsModel.IconImportError.tooLarge }
        #expect(flow.errorText == IconPickerModel.message(for: SettingsModel.IconImportError.tooLarge))
    }

    @Test func aCustomColorIsSentOnceAndClearedByItsAnswer() async {
        let flow = IconPickerFlow()
        #expect(await flow.sendCustomTint { _ in } == .ignored)
        let gate = AsyncStream<Void>.makeStream()
        var sent: [String] = []
        flow.customTint = "#123456"
        let first = Task { await flow.sendCustomTint { sent.append($0); for await _ in gate.stream { break } } }
        await waitUntil { !sent.isEmpty }
        // The editor closing meanwhile sends nothing twice.
        #expect(await flow.sendCustomTint { sent.append($0) } == .ignored)
        #expect(flow.customTint == "#123456")
        gate.continuation.yield()
        #expect(await first.value == .succeeded)
        #expect(sent == ["#123456"])
        #expect(flow.customTint == nil)
    }

    @Test func aRefusedCustomColorIsNoLongerShown() async {
        let flow = IconPickerFlow()
        flow.customTint = "#123456"
        #expect(await flow.sendCustomTint { _ in throw Boom() } == .failed)
        #expect(flow.customTint == nil)
        #expect(flow.errorText != nil)
    }

    @Test func aNewerCustomColorSurvivesTheOlderOnesAnswer() async {
        let flow = IconPickerFlow()
        flow.customTint = "#111111"
        #expect(await flow.sendCustomTint { _ in flow.customTint = "#222222" } == .succeeded)
        #expect(flow.customTint == "#222222")
        var sent: [String] = []
        #expect(await flow.sendCustomTint { sent.append($0) } == .succeeded)
        #expect(sent == ["#222222"])
    }

    @Test func closingForgetsTheTabAndTheError() async {
        let flow = IconPickerFlow()
        flow.isPresented = true
        flow.chosenTab = .image
        _ = await flow.run { throw Boom() }
        flow.isPresented = false
        #expect(flow.chosenTab == nil)
        #expect(flow.errorText == nil)
    }

    @Test func clearErrorResets() async {
        let flow = IconPickerFlow()
        _ = await flow.run { throw Boom() }
        flow.clearError()
        #expect(flow.errorText == nil)
    }
}

/// The Image tab's search (#133, #1583): candidate search state, pick routing per kind and scope.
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
            #expect(flow.isPresented)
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

    @Test func aSuccessfulPickKeepsTheFoundImages() async {
        let flow = IconPickerFlow()
        let store = FakeStore()
        store.candidates = .success([Self.logo])
        await flow.search(project, store: store)
        #expect(await flow.pick(Self.logo, project: project, scope: .useUser, store: store) == .succeeded)
        #expect(flow.searchState == .results([Self.logo]))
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

    /// #902: nobody set one, the daemon's find is in use; a bundle too (it is drawn in place, not imported).
    @Test func aDetectedImageMarksItsCandidate() {
        for (candidate, other) in [(Self.logo, Self.bundle), (Self.bundle, Self.logo)] {
            let settings = ProjectSettings(resolvedIcon: .image(path: candidate.path, token: "t"))
            #expect(IconPickerModel.isCurrent(candidate, settings: settings))
            #expect(!IconPickerModel.isCurrent(other, settings: settings))
        }
    }

    @Test func candidateLabelsAreFileNameAndKind() {
        #expect(IconPickerModel.fileName(of: Self.logo) == "logo.png")
        #expect(IconPickerModel.fileName(of: Self.bundle) == "App.icon")
        let kinds = [IconCandidateKind.xcodeAppIcon, .iconComposer, .android, .web, .file].map(IconPickerModel.kindText)
        #expect(Set(kinds).count == kinds.count)
        #expect(!kinds.contains(""))
    }
}
