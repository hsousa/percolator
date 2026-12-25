import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import PercolatorCompanion

/// #1582: a scene's space sheets and the space it waits for or lands on. The rules: Client
/// `SidebarSpacesTests`, PercolatorUI `SidebarSpaces/`.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SpacePromptsTests {
    nonisolated static let host = HostID(rawValue: "h")
    nonisolated static let a = ProjectID(host: host, local: "a"), b = ProjectID(host: host, local: "b")
    nonisolated static let home = SpaceID(host: host, local: "home"), work = SpaceID(host: host, local: "work"), play = SpaceID(host: host, local: "play")

    /// Home: a; Work: b; Play: empty.
    nonisolated static func layout(_ spaces: [SpaceID] = [home, work, play], b target: SpaceID = work) -> SidebarLayout {
        SidebarLayout(entries: [.project(a), .project(b)], spaces: spaces.map { SidebarSpace(id: $0, name: $0.local) },
                      projectSpaces: [a: home, b: target])
    }

    final class Link: DaemonLink, Sendable {
        let welcome: Welcome
        let events: AsyncStream<SequencedEvent>
        private let sink: AsyncStream<SequencedEvent>.Continuation
        private let sent = Mutex<[[SidebarOp]]>([])
        private let refuses: Bool
        /// Requests wait for their answer while true.
        let holds = Mutex(false)
        var ops: [[SidebarOp]] { sent.withLock { $0 } }

        init(refuses: Bool) {
            self.refuses = refuses
            let projects = [a, b].map { Project(id: $0, name: $0.local, path: "/\($0.local)", isGitRepository: false) }
            welcome = Welcome(protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: host,
                              snapshot: Snapshot(projects: projects, sessions: [], sidebar: layout()), seq: 0)
            (events, sink) = AsyncStream.makeStream(of: SequencedEvent.self)
        }

        func push(_ layout: SidebarLayout) { sink.yield(SequencedEvent(seq: 1, event: .sidebar(layout))) }

        func request(_ request: Request) async throws -> Response {
            guard case .sidebarApply(let params) = request else { return .accepted }
            sent.withLock { $0.append(params.ops) }
            while holds.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            return refuses ? .failure(ProtocolError(code: .invalidRequest, message: "no")) : .sidebarLayout(.empty)
        }

        func close() async { sink.finish() }
    }

    struct Connector: DaemonConnecting {
        let link: Link
        func connect() async throws -> any DaemonLink { link }
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        while !condition() {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { return false }
        }
        return true
    }

    private func connected(refuses: Bool = false) async -> (SpacePrompts, DaemonStore, Link) {
        let link = Link(refuses: refuses)
        let store = DaemonStore(connector: Connector(link: link))
        store.start()
        #expect(await eventually { if case .connected = store.connection { true } else { false } })
        return (SpacePrompts(), store, link)
    }

    private func change(_ layout: SidebarLayout, _ prompts: SpacePrompts, _ scene: inout ClientSceneState, _ store: DaemonStore, _ link: Link) async {
        let old = store.sidebar
        link.push(layout)
        #expect(await eventually { store.sidebar == layout })
        prompts.layoutChanged(in: store, was: old, scene: &scene, restoring: true)
    }

    @Test func aChipBringsBackWhatWasOpenOnlyBesideTheDetail() async {
        let (prompts, store, _) = await connected()
        var scene = ClientSceneState()
        scene.selection = .project(Self.a)
        scene.showSpaceOfSelection(in: store.sidebar) { _ in nil }
        prompts.show(Self.work, in: store, scene: &scene, restoring: true)
        #expect(scene.shownSpace(in: store.sidebar) == Self.work && scene.selection == nil)
        prompts.show(Self.home, in: store, scene: &scene, restoring: false)
        #expect(scene.shownSpace(in: store.sidebar) == Self.home && scene.selection == nil)
        prompts.show(Self.work, in: store, scene: &scene, restoring: true)
        prompts.show(Self.home, in: store, scene: &scene, restoring: true)
        #expect(scene.selection == .project(Self.a))
        await store.stop()
    }

    @Test func aSwipesSpaceShowsWhenItLandsUnlessAnythingElseSwitched() async {
        let (prompts, store, link) = await connected()
        var scene = ClientSceneState()
        prompts.willLand(on: Self.work)
        #expect(scene.shownSpace(in: store.sidebar) == Self.home && prompts.landing == Self.work, "not while it slides")
        prompts.land(in: store, scene: &scene, restoring: false)
        #expect(scene.shownSpace(in: store.sidebar) == Self.work)
        #expect(prompts.landing == Self.work, "until the list shows it: else it would start back")
        prompts.shows(Self.home)
        #expect(prompts.landing == Self.work)
        prompts.shows(Self.work)
        #expect(prompts.landing == nil)

        prompts.willLand(on: Self.work)
        prompts.land(in: store, scene: &scene, restoring: false)
        #expect(prompts.landing == nil, "shown already: no change will come")

        prompts.willLand(on: Self.home)
        prompts.show(Self.play, in: store, scene: &scene, restoring: false)
        prompts.land(in: store, scene: &scene, restoring: false)
        #expect(scene.shownSpace(in: store.sidebar) == Self.play, "a chip tapped meanwhile wins")

        prompts.willLand(on: Self.home)
        prompts.clear()
        #expect(prompts.landing == nil)

        prompts.willLand(on: Self.work)
        await change(Self.layout([Self.home, Self.play], b: Self.home), prompts, &scene, store, link)
        #expect(prompts.landing == nil, "removed under the swipe")
        await store.stop()
    }

    @Test func onlyADragMoreSidewaysThanVerticalIsASwipe() {
        #expect(SpacePan.isSideways(CGPoint(x: -300, y: 120)) && SpacePan.isSideways(CGPoint(x: 300, y: -120)))
        #expect(!SpacePan.isSideways(CGPoint(x: 120, y: 300)) && !SpacePan.isSideways(CGPoint(x: 200, y: 200)) && !SpacePan.isSideways(.zero))
    }

    @Test func aCreatedSpaceShowsOnceTheMirrorHasIt() async {
        let (prompts, store, link) = await connected()
        var scene = ClientSceneState()
        let new = SpaceID(host: Self.host, local: "new")
        prompts.show(new, in: store, scene: &scene, restoring: true)
        #expect(scene.shownSpace(in: store.sidebar) == Self.home && prompts.awaited == new)
        await change(Self.layout([Self.home, Self.work, Self.play, new]), prompts, &scene, store, link)
        #expect(scene.shownSpace(in: store.sidebar) == new && prompts.awaited == nil)
        await store.stop()
    }

    @Test func theSheetsCloseWithTheirSpaceAndWithTheHost() async {
        let layout = Self.layout([Self.home, Self.play], b: Self.home)
        for sheet in [SpacePrompts.Sheet.form(SpaceFormRequest(mode: .edit(SidebarSpace(id: Self.work, name: "work")))), .remove(Self.work)] {
            let (prompts, store, link) = await connected()
            var scene = ClientSceneState()
            prompts.sheet = sheet
            prompts.layoutChanged(in: store, was: nil, scene: &scene, restoring: true)
            #expect(prompts.sheet == sheet, "its space is there")
            await change(layout, prompts, &scene, store, link)
            #expect(prompts.sheet == nil)
            await store.stop()
        }
        let prompts = SpacePrompts()
        prompts.sheet = .form(SpaceFormRequest(mode: .create))
        prompts.clear()
        #expect(prompts.sheet == nil && prompts.awaited == nil)
    }

    @Test func onlyASpaceWithProjectsAsksBeforeItGoes() async {
        let (prompts, store, link) = await connected()
        prompts.requestRemove(Self.work, in: store) { _ in }
        #expect(prompts.sheet == .remove(Self.work) && link.ops.isEmpty)
        prompts.clear()
        prompts.requestRemove(Self.play, in: store) { _ in }
        #expect(prompts.sheet == nil)
        #expect(await eventually { link.ops == [[.deleteSpace(Self.play, into: Self.work)]] })
        await store.stop()
    }

    @Test func aRefusedRemovalWithoutAQuestionSaysSo() async {
        let (prompts, store, _) = await connected(refuses: true)
        var said: String?
        prompts.requestRemove(Self.play, in: store) { said = $0 }
        #expect(await eventually { said != nil })
        #expect(said == ErrorMessage.text(for: ProtocolError(code: .invalidRequest, message: "no")))
        await store.stop()
    }

    @Test func aSavedFormClosesAndShowsItsSpaceUnlessItWasCancelled() async {
        let (prompts, store, _) = await connected()
        var scene = ClientSceneState()
        scene.selection = .project(Self.a)
        let request = SpaceFormRequest(mode: .create)
        prompts.sheet = .form(request)
        prompts.sheet = nil
        prompts.saved(request, created: Self.play, in: store, scene: &scene, restoring: true)
        #expect(scene.selection == .project(Self.a) && scene.shownSpace(in: store.sidebar) == Self.home, "cancelled: nothing moves")
        let other = SpacePrompts.Sheet.form(SpaceFormRequest(mode: .create))
        prompts.sheet = other
        prompts.saved(request, created: Self.play, in: store, scene: &scene, restoring: true)
        #expect(prompts.sheet == other && scene.selection == .project(Self.a), "another form is up")
        prompts.sheet = .form(request)
        prompts.saved(request, created: Self.play, in: store, scene: &scene, restoring: true)
        #expect(prompts.sheet == nil && scene.shownSpace(in: store.sidebar) == Self.play)
        await store.stop()
    }

    @Test func aRefusedRemovalShowsInTheSheetThatIsUpElseInTheAlert() async throws {
        let (prompts, store, link) = await connected(refuses: true)
        let text = ErrorMessage.text(for: ProtocolError(code: .invalidRequest, message: "no"))
        let confirmation = try #require(RemoveSpaceConfirmation(space: Self.work, store: store))
        var said: [String] = []
        link.holds.withLock { $0 = true }
        prompts.requestRemove(Self.work, in: store) { _ in }
        let first = Task { await prompts.remove(confirmation, choice: .move(into: Self.home), in: store) { said.append($0) } }
        #expect(await eventually { link.ops.count == 1 && prompts.removals[Self.work] != nil })
        // Closed and opened again while it runs: still that removal, not sent twice.
        prompts.sheet = nil
        prompts.requestRemove(Self.work, in: store) { _ in }
        await prompts.remove(confirmation, choice: .move(into: Self.home), in: store) { said.append($0) }
        link.holds.withLock { $0 = false }
        await first.value
        #expect(link.ops.count == 1)
        #expect(prompts.removalError == text && said.isEmpty && prompts.removals.isEmpty)
        prompts.requestRemove(Self.work, in: store) { _ in }
        #expect(prompts.removalError == nil, "a fresh question starts clean")

        prompts.sheet = nil
        await prompts.remove(confirmation, choice: .move(into: Self.home), in: store) { said.append($0) }
        #expect(said == [text] && prompts.removalError == nil)
        await store.stop()
    }

    @Test func anotherSpaceGoesWhileOneIsStillBeingRemoved() async throws {
        let (prompts, store, link) = await connected()
        let work = try #require(RemoveSpaceConfirmation(space: Self.work, store: store))
        link.holds.withLock { $0 = true }
        let first = Task { await prompts.remove(work, choice: .move(into: Self.home), in: store) { _ in } }
        #expect(await eventually { prompts.removals[Self.work] != nil })
        prompts.requestRemove(Self.play, in: store) { _ in }
        #expect(await eventually { prompts.removals.count == 2 })
        link.holds.withLock { $0 = false }
        await first.value
        #expect(await eventually { prompts.removals.isEmpty })
        #expect(link.ops.count == 2)
        await store.stop()
    }

    @Test func aRemovedSpaceClosesItsSheet() async throws {
        let (prompts, store, _) = await connected()
        let confirmation = try #require(RemoveSpaceConfirmation(space: Self.work, store: store))
        prompts.requestRemove(Self.work, in: store) { _ in }
        await prompts.remove(confirmation, choice: .move(into: Self.home), in: store) { _ in }
        #expect(prompts.sheet == nil && prompts.removals.isEmpty)
        await store.stop()
    }
}
