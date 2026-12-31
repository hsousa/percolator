import Foundation
import Observation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// A `BrowserTabSource` with a mutable mirror, recorded requests, gates and per-tab viewer streams.
@MainActor @Observable
final class FakeBrowserTabSource: BrowserTabSource {
    var sessions: [SessionID: Session] = [:]
    @ObservationIgnored private(set) var geometries: [BrowserGeometryParams] = []
    @ObservationIgnored private(set) var inputs: [[String: String]] = []
    /// The surface each input named (nil = page), in order.
    @ObservationIgnored private(set) var inputSurfaces: [BrowserSurface?] = []
    @ObservationIgnored var geometryError: (any Error)?
    @ObservationIgnored var inputError: (any Error)?
    /// Per-call results consumed at call entry (nil = success); empty falls back to `geometryError`.
    @ObservationIgnored var geometryScript: [(any Error)?] = []
    @ObservationIgnored var holdsGeometry = false
    @ObservationIgnored var holdsInput = false
    @ObservationIgnored private var heldGeometry: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var heldInput: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var viewers: [BrowserSurface: [BrowserTabID: AsyncStream<BrowserViewerKind>.Continuation]] = [:]
    var linkGeneration = 0
    @ObservationIgnored private(set) var viewerAttaches: [Bool] = []
    /// The surface each attach/detach named (nil = page), in order.
    @ObservationIgnored private(set) var viewerSurfaces: [BrowserSurface?] = []
    @ObservationIgnored private(set) var nativeAnswers: [BrowserNativeAnswerParams] = []
    @ObservationIgnored var holdsViewer = false
    @ObservationIgnored var answerError: (any Error)?
    @ObservationIgnored private var heldViewer: [CheckedContinuation<Void, Never>] = []

    func setBrowserViewer(_ tab: BrowserTabID, attached: Bool, surface: BrowserSurface?) async throws {
        viewerAttaches.append(attached)
        viewerSurfaces.append(surface)
        if holdsViewer { await withCheckedContinuation { heldViewer.append($0) } }
    }

    func answerBrowserNative(_ params: BrowserNativeAnswerParams) async throws {
        nativeAnswers.append(params)
        if let answerError { throw answerError }
    }

    func releaseViewer() {
        let held = heldViewer
        heldViewer = []
        for continuation in held { continuation.resume() }
    }

    func session(_ id: SessionID) -> Session? { sessions[id] }

    func setBrowserGeometry(_ params: BrowserGeometryParams) async throws -> BrowserViewport {
        geometries.append(params)
        let scripted = geometryScript.isEmpty ? geometryError : geometryScript.removeFirst()
        if holdsGeometry { await withCheckedContinuation { heldGeometry.append($0) } }
        if let scripted { throw scripted }
        return BrowserViewport(w: params.w, h: params.h, scale: params.scale ?? 1)
    }

    func sendBrowserInput(_ params: BrowserInputParams) async throws {
        inputs.append(params.args)
        inputSurfaces.append(params.surface)
        if holdsInput { await withCheckedContinuation { heldInput.append($0) } }
        if let inputError { throw inputError }
    }

    func browserViewerEvents(for tab: BrowserTabID, surface: BrowserSurface) -> AsyncStream<BrowserViewerKind> {
        let (stream, continuation) = AsyncStream.makeStream(of: BrowserViewerKind.self)
        viewers[surface, default: [:]][tab] = continuation
        return stream
    }

    func releaseGeometry() {
        let held = heldGeometry
        heldGeometry = []
        for continuation in held { continuation.resume() }
    }

    func releaseInput() {
        let held = heldInput
        heldInput = []
        for continuation in held { continuation.resume() }
    }

    func emit(_ kind: BrowserViewerKind, to tab: BrowserTabID, surface: BrowserSurface = .page) {
        viewers[surface]?[tab]?.yield(kind)
    }

    func removeTab(_ key: BrowserTabKey) {
        guard var session = sessions[key.session] else { return }
        session.browserTabs = session.browserTabs?.filter { $0.id != key.tab }
        sessions[key.session] = session
    }

    func setContext(_ context: UInt32?, of key: BrowserTabKey) {
        guard var session = sessions[key.session], var tabs = session.browserTabs,
              let index = tabs.firstIndex(where: { $0.id == key.tab }) else { return }
        tabs[index].contextID = context
        session.browserTabs = tabs
        sessions[key.session] = session
    }

    /// The tab's open inspector (nil = closed), as `browser.tabState` would mirror it.
    func setInspector(_ inspector: BrowserInspector?, of key: BrowserTabKey) {
        guard var session = sessions[key.session], var tabs = session.browserTabs,
              let index = tabs.firstIndex(where: { $0.id == key.tab }) else { return }
        tabs[index].inspector = inspector
        session.browserTabs = tabs
        sessions[key.session] = session
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserTabModelTests {
    static let tab = BrowserTabID(host: Fixtures.host, local: "b")

    private func fixture(context: UInt32? = nil) -> (FakeBrowserTabSource, BrowserTabKey) {
        let source = FakeBrowserTabSource()
        var session = Fixtures.session("main", in: Fixtures.project())
        session.browserTabs = [BrowserTab(id: Self.tab, url: "https://a.test/", contextID: context)]
        source.sessions[session.id] = session
        return (source, BrowserTabKey(session: session.id, tab: Self.tab))
    }

    /// Lets already-scheduled main-actor work run (negative checks: nothing more is sent).
    private func drain() async {
        for _ in 0..<50 { await Task.yield() }
    }

    private func geometry(_ w: Int, x: Double = 10) -> BrowserGeometryParams {
        BrowserGeometryParams(tabID: Self.tab, w: w, h: 600, scale: 2, x: x, y: 20, below: 3)
    }

    /// Bounded poll for state that isn't observable (fakes' recordings).
    private func poll(_ condition: @MainActor () -> Bool) async -> Bool {
        await waitFor(condition)
    }

    @Test func theTopicIsHeldFromStartToStopNotPerRequest() async {
        let (source, key) = fixture(context: 5)
        let topics = FakeTopics()
        let model = BrowserTabModel(key: key, source: source, topic: SessionTopic(topics, session: key.session))
        model.start()
        #expect(await poll { topics.calls == [.follow(key.session)] })
        model.setGeometry(geometry(800))
        model.send(.mouse(try! .init(phase: .down, x: 1, y: 1)))
        await model.settle()
        #expect(topics.calls == [.follow(key.session)], "requests add no sub/unsub")
        await model.stop()
        #expect(topics.calls == [.follow(key.session), .unfollow(key.session)])
    }

    @Test func aStopBeforeTheJoinHoldsNothing() async {
        let (source, key) = fixture()
        let topics = FakeTopics()
        let model = BrowserTabModel(key: key, source: source, topic: SessionTopic(topics, session: key.session))
        let (signal, open) = AsyncStream.makeStream(of: Void.self)
        let gate = Task<Void, Never> { for await _ in signal {} }
        model.start(after: gate)
        let stopping = Task { await model.stop() }
        await drain()
        open.finish()  // stop waits for the events task, which waits for the gate
        await stopping.value
        await gate.value
        #expect(topics.calls.isEmpty)
    }

    @Test func theContextFollowsTheMirrorAndClearsViewerState() async {
        let (source, key) = fixture()
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(model.contextID == nil && !model.hadContext)
        source.setContext(5, of: key)
        await waitUntil { model.contextID == 5 && model.hadContext }
        source.emit(.cursor(2), to: Self.tab)
        source.emit(.caret(BrowserCaret(x: 1, y: 2, w: 1, h: 18)), to: Self.tab)
        await waitUntil { model.cursor == 2 && model.caret != nil }
        source.setContext(nil, of: key)
        await waitUntil { model.caret == nil && model.cursor == 0 }
        #expect(model.hadContext, "the blank state knows a page was shown")
        await model.stop()
    }

    @Test func theStatusURLFollowsTheHostAndGoesWithThePointerAndThePage() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        source.emit(.status("https://a.test/"), to: Self.tab)
        await waitUntil { model.statusURL == "https://a.test/" }
        source.emit(.status(""), to: Self.tab)
        await waitUntil { model.statusURL == nil }
        source.emit(.status("https://b.test/"), to: Self.tab)
        await waitUntil { model.statusURL != nil }
        model.clearStatus()
        #expect(model.statusURL == nil)
        source.emit(.status("https://c.test/"), to: Self.tab)
        await waitUntil { model.statusURL != nil }
        source.setContext(nil, of: key)
        await waitUntil { model.statusURL == nil }
        await model.stop()
    }

    @Test func theSwipeFollowsTheHostAndGoesWithThePage() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        let half = BrowserSwipe(direction: .back, progress: 0.5)
        source.emit(.swipe(half), to: Self.tab)
        await waitUntil { model.swipe == half }
        source.emit(.swipe(.over), to: Self.tab)
        await waitUntil { model.swipe == nil }
        source.emit(.swipe(half), to: Self.tab)
        await waitUntil { model.swipe != nil }
        source.setContext(6, of: key)
        await waitUntil { model.swipe == nil }
        await model.stop()
    }

    @Test func unhandledKeysGoToTheHandler() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        var keys: [BrowserHostKeyUnhandled] = []
        model.onKeyUnhandled = { keys.append($0) }
        model.start()
        let key12 = BrowserHostKeyUnhandled(code: 12, chars: "q", mods: 8)
        source.emit(.keyUnhandled(key12), to: Self.tab)
        #expect(await poll { keys == [key12] })
        await model.stop()
        source.emit(.keyUnhandled(key12), to: Self.tab)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(keys.count == 1, "nothing after stop")
    }

    @Test func geometryIsCoalescedNewestWinsAndEqualSkipped() async {
        let (source, key) = fixture()
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        source.holdsGeometry = true
        model.setGeometry(geometry(800))
        #expect(await poll { source.geometries.count == 1 })
        model.setGeometry(geometry(801))
        model.setGeometry(geometry(802))
        source.holdsGeometry = false
        source.releaseGeometry()
        await model.settle()
        #expect(source.geometries.map(\.w) == [800, 802])
        model.setGeometry(geometry(802))
        await model.settle()
        #expect(source.geometries.count == 2, "an equal geometry isn't sent again")
        await model.stop()
    }

    @Test func aRefusedGeometryIsShownAndOnlyANewerOneRetries() async {
        let (source, key) = fixture()
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        source.geometryError = ProtocolError(code: .browserUnavailable, message: "fused")
        model.setGeometry(geometry(800))
        await model.settle()
        #expect(model.failure?.code == .browserUnavailable)
        model.setGeometry(geometry(800))
        await model.settle()
        #expect(source.geometries.count == 1, "the same refused size isn't hammered")
        source.geometryError = nil
        model.setGeometry(geometry(900))
        await model.settle()
        #expect(model.failure == nil && source.geometries.map(\.w) == [800, 900])
        // A transport error (no daemon answer) isn't shown as the browser's.
        source.geometryError = ClientError.connectionClosed
        model.setGeometry(geometry(901))
        await model.settle()
        #expect(model.failure == nil)
        await model.stop()
    }

    /// A reload/crash/relaunch changes or drops the context: the last geometry goes again (a lost host relaunches on
    /// it; the replay restores only the size, not the screen origin), and focus is re-sent.
    @Test func aChangedOrLostContextResendsGeometryAndFocus() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.setGeometry(geometry(800))
        model.setFocus(true)
        await model.settle()
        #expect(source.geometries.count == 1 && source.inputs == [["type": "focus", "on": "true"]])
        source.setContext(6, of: key)
        #expect(await poll { source.geometries.count == 2 })
        await model.settle()
        #expect(source.inputs.count == 2 && source.inputs.last == ["type": "focus", "on": "true"])
        source.setContext(nil, of: key)
        #expect(await poll { source.geometries.count == 3 })
        await model.stop()
    }

    @Test func inputWaitsForAContextAndGoesInOrder() async {
        let (source, key) = fixture()
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.send(.mouse(try! .init(phase: .down, x: 1, y: 1)))
        model.setFocus(true)
        await model.settle()
        #expect(source.inputs.isEmpty, "nothing to act on without a page")
        source.setContext(5, of: key)
        await waitUntil { model.contextID == 5 }
        #expect(await poll { source.inputs == [["type": "focus", "on": "true"]] }, "the wanted focus goes once a page shows")
        source.holdsInput = true
        model.send(.mouse(try! .init(phase: .down, x: 1, y: 1)))
        #expect(await poll { source.inputs.count == 2 })
        model.send(.mouse(try! .init(phase: .drag, x: 2, y: 2)))
        model.send(.mouse(try! .init(phase: .drag, x: 3, y: 3)))
        model.send(.mouse(try! .init(phase: .up, x: 3, y: 3)))
        model.setFocus(true)
        source.holdsInput = false
        source.releaseInput()
        await model.settle()
        #expect(source.inputs.dropFirst(2).map { $0["phase"] } == ["drag", "up"], "drags coalesced, order kept, focus deduped")
        #expect(source.inputs.dropFirst(2).first?["x"] == "3")
        await model.stop()
    }

    @Test func coalescingRules() throws {
        var queue: [BrowserHostInput] = [.mouse(try .init(phase: .move, x: 1, y: 1))]
        #expect(BrowserTabModel.coalesce(.mouse(try .init(phase: .move, x: 2, y: 2)), into: &queue))
        #expect(queue == [.mouse(try .init(phase: .move, x: 2, y: 2))])
        #expect(!BrowserTabModel.coalesce(.mouse(try .init(phase: .down, x: 2, y: 2)), into: &queue), "clicks never merge")
        #expect(!BrowserTabModel.coalesce(.mouse(try .init(phase: .move, x: 2, y: 2, mods: 1)), into: &queue), "other mods")
        queue = [.scroll(try .init(x: 1, y: 1, dx: 0, dy: -10, precise: true, phase: .change))]
        #expect(BrowserTabModel.coalesce(.scroll(try .init(x: 5, y: 6, dx: 1, dy: -20, precise: true, phase: .change)), into: &queue))
        #expect(queue == [.scroll(try .init(x: 5, y: 6, dx: 1, dy: -30, precise: true, phase: .change))])
        #expect(!BrowserTabModel.coalesce(.scroll(try .init(x: 5, y: 6, dy: -1, precise: true, phase: .end)), into: &queue), "phase edges stay")
        queue = [.scroll(try .init(x: 1, y: 1, dy: -1, precise: true, phase: .begin))]
        #expect(!BrowserTabModel.coalesce(.scroll(try .init(x: 1, y: 1, dy: -1, precise: true, phase: .begin)), into: &queue))
        queue = []
        #expect(!BrowserTabModel.coalesce(.focus(true), into: &queue))
    }

    /// Holds the first input in flight, then queues `count` uncoalescable drags (x = 1...count).
    private func fillWithDrags(_ model: BrowserTabModel, _ source: FakeBrowserTabSource, count: Int) async throws {
        source.holdsInput = true
        model.send(.mouse(try .init(phase: .down, x: 0, y: 0)))
        #expect(await poll { source.inputs.count == 1 })
        for i in 1...count {
            model.send(.mouse(try .init(phase: .drag, button: i.isMultiple(of: 2) ? .left : .right, x: Double(i), y: 1)))
        }
    }

    private func finish(_ model: BrowserTabModel, _ source: FakeBrowserTabSource) async {
        source.holdsInput = false
        source.releaseInput()
        await model.settle()
    }

    @Test func aFullQueueShedsTheOldestMotionAndKeepsEdgesKeysTextScrollAndFocus() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        let max = BrowserTabModel.maxQueuedInputs
        try await fillWithDrags(model, source, count: max)
        model.send(.mouse(try .init(phase: .up, x: 2, y: 2)))
        model.send(.scroll(try .init(x: 1, y: 1, precise: true, phase: .begin)))
        model.send(.key(try .init(down: true, code: 0, chars: "a")))
        model.send(.text(try .init(calls: "[]")))
        model.send(.scroll(try .init(x: 1, y: 1, precise: true, phase: .end)))
        model.setFocus(true)
        await finish(model, source)
        #expect(source.inputs.count == max + 1, "one in flight + the queue, motion shed for the six")
        let tail = source.inputs.suffix(6)
        #expect(tail.map { $0["type"] } == ["mouse", "scroll", "key", "text", "scroll", "focus"])
        #expect(tail.first?["phase"] == "up" && tail.dropFirst().first?["phase"] == "begin")
        #expect(source.inputs.dropFirst().first?["x"] == "7", "the six oldest drags (x 1...6) went first")
        await model.stop()
    }

    @Test func aFullQueueKeepsTheNewestMotion() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        let max = BrowserTabModel.maxQueuedInputs
        try await fillWithDrags(model, source, count: max + 10)
        await finish(model, source)
        #expect(source.inputs.count == max + 1, "one in flight + the queue")
        #expect(source.inputs.last?["x"] == String(max + 10), "the newest drag is kept")
        #expect(source.inputs.dropFirst().first?["x"] == "11", "the ten oldest were shed")
        await model.stop()
    }

    @Test func theHardCapDropsTheOldestNonEdgesThenTheOldestButKeepsTheLatestFocus() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        let hard = BrowserTabModel.hardQueuedInputs
        source.holdsInput = true
        model.send(.mouse(try .init(phase: .down, x: 0, y: 0)))
        #expect(await poll { source.inputs.count == 1 })
        for _ in 0..<hard { model.send(.text(try .init(calls: "[]"))) }
        model.send(.mouse(try .init(phase: .up, x: 1, y: 1)))
        #expect(source.inputs.count == 1)
        for i in 0..<(hard + 20) {
            model.send(.mouse(try .init(phase: i.isMultiple(of: 2) ? .down : .up, x: Double(i), y: 1)))
        }
        model.setFocus(true)
        await finish(model, source)
        #expect(source.inputs.count == hard + 1, "in flight + the hard cap")
        #expect(source.inputs.last == ["type": "focus", "on": "true"])
        #expect(!source.inputs.dropFirst().contains { $0["type"] == "text" }, "texts were the first to go")
        await model.stop()
    }

    @Test func aContextChangeWhileGeometryIsInFlightStillResends() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        source.holdsGeometry = true
        model.setGeometry(geometry(800))
        #expect(await poll { source.geometries.count == 1 })
        source.setContext(6, of: key)
        #expect(await poll { model.contextChanges == 1 })
        source.holdsGeometry = false
        source.releaseGeometry()
        #expect(await poll { source.geometries.count == 2 }, "the answer to the old page's request doesn't count as applied")
        await model.settle()
        #expect(source.geometries.count == 2)
        await model.stop()
    }

    @Test func aStaleRefusalDoesNotShowAsTheFailure() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        source.geometryScript = [ProtocolError(code: .browserUnavailable, message: "old page"), nil]
        source.holdsGeometry = true
        model.setGeometry(geometry(800))
        #expect(await poll { source.geometries.count == 1 })
        source.setContext(6, of: key)
        #expect(await poll { model.contextChanges == 1 })
        source.releaseGeometry()
        #expect(await poll { source.geometries.count == 2 })
        #expect(model.failure == nil, "the answer to the old page's request is not the new page's failure")
        source.holdsGeometry = false
        source.releaseGeometry()
        await model.settle()
        #expect(model.failure == nil)
        await model.stop()
    }

    @Test func aRefusedResendAfterACrashIsRetriedWhenTheContextReturns() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.setGeometry(geometry(800))
        await model.settle()
        source.geometryError = ProtocolError(code: .browserUnavailable, message: "relaunching")
        source.setContext(nil, of: key)
        #expect(await poll { source.geometries.count == 2 })
        await model.settle()
        #expect(model.failure?.code == .browserUnavailable)
        source.geometryError = nil
        source.setContext(7, of: key)
        #expect(await poll { source.geometries.count == 3 }, "the window origin is restored when a page returns")
        await model.settle()
        #expect(model.failure == nil)
        await model.stop()
    }

    @Test func aContextReturningAfterANilSeenAtStartResends() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.setGeometry(geometry(800))
        await model.settle()
        // Value -> nil -> value with the nil resend succeeding: still one more for the new page.
        source.setContext(nil, of: key)
        #expect(await poll { source.geometries.count == 2 })
        await model.settle()
        source.setContext(8, of: key)
        #expect(await poll { source.geometries.count == 3 })
        await model.stop()
    }

    @Test func staleQueuedInputIsDroppedAndOpenGesturesAreClosedOnAContextChange() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.setFocus(true)
        await model.settle()
        source.holdsInput = true
        model.send(.mouse(try .init(phase: .down, x: 1, y: 1)))
        #expect(await poll { source.inputs.count == 2 })
        model.send(.mouse(try .init(phase: .drag, x: 4, y: 4)))
        model.send(.mouse(try .init(phase: .up, x: 5, y: 5)))
        model.send(.mouse(try .init(phase: .down, x: 9, y: 9)))
        source.setContext(6, of: key)
        #expect(await poll { model.contextChanges == 1 })
        source.holdsInput = false
        source.releaseInput()
        await model.settle()
        let rest = source.inputs.dropFirst(2).map { ($0["type"] ?? "", $0["phase"] ?? "", $0["x"] ?? "") }
        #expect(rest.map(\.1) == ["up", ""], "stale drag/up/down gone; the sent down is closed, then one focus")
        #expect(rest.map(\.0) == ["mouse", "focus"])
        await model.stop()
    }

    @Test func openKeysAndScrollsAreClosedOnAContextChangeButNotOnALostPage() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.send(.key(try .init(down: true, code: 0, chars: "a")))
        model.send(.scroll(try .init(x: 1, y: 1, dy: -5, precise: true, phase: .begin)))
        model.send(.scroll(try .init(x: 1, y: 1, dy: -5, precise: true, phase: .change)))
        await model.settle()
        source.setContext(6, of: key)
        #expect(await poll { model.contextChanges == 1 })
        await model.settle()
        let tail = source.inputs.suffix(2)
        #expect(tail.contains { $0["type"] == "key" && $0["phase"] == "up" && $0["code"] == "0" })
        #expect(tail.contains { $0["type"] == "scroll" && $0["phase"] == "end" })
        let sent = source.inputs.count
        source.setContext(nil, of: key)
        #expect(await poll { model.contextChanges == 2 })
        await model.settle()
        #expect(source.inputs.count == sent, "nothing is sent to a lost page")
        await model.stop()
    }

    private func modifier(_ code: UInt16, down: Bool, mods: UInt8) throws -> BrowserHostInput {
        .key(try .init(down: down, code: code, mods: mods))
    }

    private func phaseCodeMods(_ inputs: some Sequence<[String: String]>) -> [[String?]] {
        inputs.map { [$0["type"], $0["phase"] ?? $0["on"], $0["code"], $0["mods"]] }
    }

    /// #373: a held modifier is let go before a blur (its real up goes to whatever has the keyboard now): each one, left
    /// and right apart, highest bit first, its bit cleared from the latest mods; Caps Lock (a toggle) stays on.
    @Test func aBlurLetsGoOfHeldModifiersFirst() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.setFocus(true)
        model.send(try modifier(0x38, down: true, mods: 1))   // ⇧
        model.send(try modifier(0x3C, down: true, mods: 1))   // right ⇧
        model.send(try modifier(0x3A, down: true, mods: 5))   // ⌥
        model.send(try modifier(0x39, down: true, mods: 21))  // Caps Lock on
        await model.settle()
        let before = source.inputs.count
        model.setFocus(false)
        await model.settle()
        #expect(phaseCodeMods(source.inputs.dropFirst(before)) == [
            ["key", "up", "58", "17"], ["key", "up", "60", "16"], ["key", "up", "56", "16"], ["focus", "false", nil, nil],
        ])
        model.setFocus(true)
        model.setFocus(false)
        await model.settle()
        #expect(source.inputs.count == before + 6, "let go once: the next blur has nothing to let go")
        await model.stop()
    }

    /// #1646: notes mode takes the keys from the page without blurring it.
    @Test func lettingGoOfWhatIsHeldKeepsTheFocus() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.setFocus(true)
        model.send(try modifier(0x38, down: true, mods: 1))
        model.send(.key(try BrowserHostInput.Key(down: true, code: 0, mods: 1)))
        await model.settle()
        let before = source.inputs.count
        model.releaseHeld()
        await model.settle()
        #expect(phaseCodeMods(source.inputs.dropFirst(before)) == [["key", "up", "0", "1"], ["key", "up", "56", nil]])
        model.releaseHeld()
        await model.settle()
        #expect(source.inputs.count == before + 2, "let go once")
        await model.stop()
    }

    @Test func aBlurDoesNotLetGoAgainOfAModifierWhoseUpIsQueued() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.setFocus(true)
        #expect(await poll { source.inputs.count == 1 })
        source.holdsInput = true
        model.send(try modifier(0x37, down: true, mods: 8))
        #expect(await poll { source.inputs.count == 2 })
        model.send(try modifier(0x37, down: false, mods: 0))
        model.setFocus(false)
        source.holdsInput = false
        source.releaseInput()
        await model.settle()
        #expect(phaseCodeMods(source.inputs.dropFirst(1)) == [["key", "down", "55", "8"], ["key", "up", "55", nil], ["focus", "false", nil, nil]])
        await model.stop()
    }

    /// #373: a page change or a stop closes held modifiers like other keys, with a valid up (bit cleared); never Caps Lock.
    @Test func openModifiersCloseWithAValidUpOnAContextChangeAndAStop() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.send(try modifier(0x3B, down: true, mods: 2))   // ⌃
        model.send(try modifier(0x39, down: true, mods: 18))  // Caps Lock on
        await model.settle()
        source.setContext(6, of: key)
        #expect(await poll { model.contextChanges == 1 })
        await model.settle()
        #expect(phaseCodeMods(source.inputs.suffix(1)) == [["key", "up", "59", "16"]])
        model.send(try modifier(0x37, down: true, mods: 24))  // ⌘ on the new page
        await model.settle()
        let before = source.inputs.count
        await model.stop()
        #expect(phaseCodeMods(source.inputs.dropFirst(before)) == [["key", "up", "55", "16"]])
    }

    @Test func focusDedupeLooksAtTheLastQueuedFocus() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        source.holdsInput = true
        model.setFocus(true)
        #expect(await poll { source.inputs.count == 1 })
        model.setFocus(false)
        model.setFocus(true)
        model.setFocus(true)
        source.holdsInput = false
        source.releaseInput()
        await model.settle()
        #expect(source.inputs.map { $0["on"] } == ["true", "false", "true"], "the host ends focused, as the model believes")
        await model.stop()
    }

    @Test func startWithAContextIsABaselineNotAChange() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(model.hadContext)
        model.setGeometry(geometry(800))
        await model.settle()
        source.setContext(5, of: key)
        source.emit(.cursor(4), to: Self.tab)
        #expect(await poll { model.cursor == 4 })
        #expect(model.contextChanges == 0 && source.geometries.count == 1, "no duplicate resend for the context shown at start")
        await model.stop()
    }

    @Test func aContextLostBeforeTheFirstObservationIsHandled() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.setGeometry(geometry(800))
        source.setContext(nil, of: key)
        #expect(await poll { model.contextChanges == 1 })
        await model.settle()
        #expect(await poll { source.geometries.count == 2 }, "the lost page counts as a change from the baseline")
        model.send(.mouse(try .init(phase: .down, x: 1, y: 1)))
        await model.settle()
        #expect(source.inputs.isEmpty && model.cursor == 0 && model.caret == nil)
        await model.stop()
    }

    @Test func aTabRemovedFromTheMirrorFailsGeometryWithoutCrashing() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.setGeometry(geometry(800))
        await model.settle()
        source.geometryError = ProtocolError(code: .notFound, message: "no tab")
        source.removeTab(key)
        #expect(await poll { source.geometries.count == 2 })
        await model.settle()
        #expect(model.failure?.code == .notFound && model.contextID == nil && model.tab == nil)
        await model.stop()
    }

    @Test func browserTakenOnInputAndGeometryIsHandled() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        source.inputError = ProtocolError(code: .browserTaken, message: "taken")
        model.send(.mouse(try .init(phase: .down, x: 1, y: 1)))
        model.send(.mouse(try .init(phase: .up, x: 1, y: 1)))
        await model.settle()
        #expect(source.inputs.count == 2, "a refusal doesn't stall the queue")
        source.geometryError = ProtocolError(code: .browserTaken, message: "taken")
        model.setGeometry(geometry(800))
        await model.settle()
        #expect(model.failure?.code == .browserTaken)
        await model.stop()
    }

    @Test func theRegistrySharesOneModelPerTab() async {
        let (source, key) = fixture()
        let registry = BrowserTabModelRegistry { BrowserTabModel(key: $0, source: source) }
        let a = registry.acquire(key)
        let b = registry.acquire(key)
        #expect(a === b && registry.useCount(of: key) == 2)
        registry.release(key)
        registry.release(key)
        await registry.settle()
        #expect(registry.existing(key) == nil)
    }

    @Test func stopCancelsInFlightWorkAndLaterCallsDoNothing() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        source.holdsGeometry = true
        source.holdsInput = true
        model.setGeometry(geometry(800))
        model.send(.mouse(try! .init(phase: .down, x: 1, y: 1)))
        #expect(await poll { source.geometries.count == 1 && source.inputs.count == 1 })
        model.send(.mouse(try! .init(phase: .drag, x: 3, y: 3)))
        let stopping = Task { await model.stop() }
        source.holdsInput = false
        source.releaseGeometry()
        source.releaseInput()
        await stopping.value
        await model.settle()
        model.setGeometry(geometry(900))
        model.send(.mouse(try! .init(phase: .down, x: 2, y: 2)))
        model.setFocus(true)
        await model.settle()
        #expect(source.geometries.count == 1, "nothing new after stop")
        #expect(source.inputs.map { $0["phase"] } == ["down", "up"], "the queued drag dropped; the open button closed once, after the down")
        #expect(model.failure == nil)
    }

    @Test func stopClosesOpenGesturesAndBlursAFocusedPage() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.setFocus(true)
        model.send(.key(try .init(down: true, code: 0, chars: "a")))
        model.send(.mouse(try .init(phase: .down, button: .right, x: 4, y: 4)))
        await model.settle()
        await model.stop()
        let tail = source.inputs.dropFirst(3)
        #expect(tail.count == 3)
        #expect(tail.contains { $0["type"] == "key" && $0["phase"] == "up" && $0["code"] == "0" })
        #expect(tail.contains { $0["type"] == "mouse" && $0["phase"] == "up" && $0["button"] == "right" })
        #expect(tail.last == ["type": "focus", "on": "false"], "focus(false) last")
    }

    @Test func stopSendsNothingWithoutAPageOrOpenInput() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.send(.mouse(try .init(phase: .down, x: 1, y: 1)))
        model.send(.mouse(try .init(phase: .up, x: 1, y: 1)))
        model.setFocus(false)
        await model.settle()
        let sent = source.inputs.count
        await model.stop()
        #expect(source.inputs.count == sent, "nothing open, page not focused")
        let (lost, lostKey) = fixture(context: 5)
        let other = BrowserTabModel(key: lostKey, source: lost)
        other.start()
        other.setFocus(true)
        other.send(.mouse(try .init(phase: .down, x: 1, y: 1)))
        await other.settle()
        lost.setContext(nil, of: lostKey)
        #expect(await poll { other.contextChanges == 1 })
        let before = lost.inputs.count
        await other.stop()
        #expect(lost.inputs.count == before, "a lost page gets nothing")
    }

    @Test func aHungFarewellNeverHoldsUpStop() async throws {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.farewellLimit = .milliseconds(50)
        model.start()
        model.send(.mouse(try .init(phase: .down, x: 1, y: 1)))
        await model.settle()
        source.holdsInput = true
        let start = ContinuousClock.now
        await model.stop()
        #expect(ContinuousClock.now - start < TestTiming.prompt, "the held input hangs until released: bounded by the farewell limit")
        #expect(source.inputs.last?["phase"] == "up", "tried")
        source.holdsInput = false
        source.releaseInput()
    }

    @Test func aStopWhileTheViewerStreamIsOpenReturns() async {
        let (source, key) = fixture()
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        await model.stop()
        source.emit(.cursor(3), to: Self.tab)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(model.cursor == 0, "a stopped model reads nothing")
    }

    @Test func theRegistryStopsAndLeavesTheTopicOnTheLastRelease() async {
        let (source, key) = fixture(context: 5)
        let topics = FakeTopics()
        let registry = BrowserTabModelRegistry { BrowserTabModel(key: $0, source: source, topic: SessionTopic(topics, session: $0.session)) }
        _ = registry.acquire(key)
        #expect(await poll { topics.calls == [.follow(key.session)] })
        registry.release(key)
        await registry.settle()
        #expect(topics.calls == [.follow(key.session), .unfollow(key.session)])
    }

    // MARK: Native UI (#344)

    private static let menu = BrowserMenu(id: 1, kind: .context, x: 1, y: 2, items: [BrowserMenuItem(title: "A")])

    @Test func theViewerAttachesOnStartAndDetachesOnStop() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        await model.stop()
        #expect(source.viewerAttaches == [true, false])
    }

    @Test func aStopBeforeTheJoinAttachesNothing() async {
        let (source, key) = fixture()
        let model = BrowserTabModel(key: key, source: source, topic: SessionTopic(FakeTopics(), session: key.session))
        let (signal, open) = AsyncStream.makeStream(of: Void.self)
        let gate = Task<Void, Never> { for await _ in signal {} }
        model.start(after: gate)
        let stopping = Task { await model.stop() }
        await drain()
        open.finish()  // stop waits for the events task, which waits for the gate
        await stopping.value
        await gate.value
        await drain()
        #expect(source.viewerAttaches.isEmpty && model.viewerSends.isEmpty)
    }

    @Test func aHungDetachNeverHoldsUpStop() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.farewellLimit = .milliseconds(50)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        source.holdsViewer = true
        let started = ContinuousClock.now
        await model.stop()
        #expect(ContinuousClock.now - started < TestTiming.prompt, "the held detach hangs until released")
        #expect(model.viewerSends == [true, false])
        source.releaseViewer()
    }

    @Test func aNewLinkReattachesAndDropsWhatWasPending() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        source.emit(.menu(Self.menu), to: Self.tab)
        await waitUntil { model.pendingNativeUI == .menu(Self.menu) }
        source.linkGeneration += 1
        await waitUntil { model.pendingNativeUI == nil }
        #expect(await poll { source.viewerAttaches == [true, true] })
        #expect(source.nativeAnswers.isEmpty, "the daemon dropped it with the old link: nothing to answer")
        await model.stop()
    }

    @Test func requestsArePendingOneAtATimeAndAnsweredOnce() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        let file = BrowserFileChooser(id: 2, mode: .open)
        source.emit(.fileChooser(file), to: Self.tab)
        await waitUntil { model.pendingNativeUI == .fileChooser(file) }
        source.emit(.permission(BrowserPermission(id: 3, origin: "o", kinds: ["camera"])), to: Self.tab)
        #expect(await poll { source.nativeAnswers.map(\.id) == [3] })
        #expect(source.nativeAnswers.first?.answer == .dismiss && model.pendingNativeUI == .fileChooser(file),
                "a busy refusal of a permission dismisses it, never denies it")
        source.emit(.menu(Self.menu), to: Self.tab)
        await waitUntil { model.pendingNativeUI == .menu(Self.menu) }
        #expect(await poll { source.nativeAnswers.map(\.id) == [3, 2] })
        #expect(source.nativeAnswers.last?.answer == .dismiss)
        model.answer(2, with: .index(0))  // not the pending one: nothing
        model.answer(1, with: .index(0))
        model.answer(1, with: .index(0))  // answered already: nothing
        #expect(model.pendingNativeUI == nil)
        #expect(await poll { source.nativeAnswers.count == 3 })
        #expect(source.nativeAnswers.last == BrowserNativeAnswerParams(tabID: Self.tab, id: 1, answer: .index(0)))
        await model.stop()
    }

    @Test func aHostCancellationOrALostPageClearsWithoutAnswering() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        source.emit(.menu(Self.menu), to: Self.tab)
        await waitUntil { model.pendingNativeUI != nil }
        source.emit(.nativeCancelled(99), to: Self.tab)
        source.emit(.cursor(2), to: Self.tab)
        await waitUntil { model.cursor == 2 }
        #expect(model.pendingNativeUI == .menu(Self.menu), "another id's cancellation keeps it")
        source.emit(.nativeCancelled(1), to: Self.tab)
        await waitUntil { model.pendingNativeUI == nil }
        source.emit(.permission(BrowserPermission(id: 4, origin: "o", kinds: ["camera"])), to: Self.tab)
        await waitUntil { model.pendingNativeUI != nil }
        source.setContext(nil, of: key)
        await waitUntil { model.pendingNativeUI == nil }
        #expect(source.nativeAnswers.isEmpty)
        await model.stop()
    }

    /// Automatic refusals are `dismiss` for every kind: `allow(false)` (DENY) sticks to the origin, only the person's Deny.
    @Test func refusalsDismiss() {
        #expect(BrowserNativeUI.menu(Self.menu).refusal == .dismiss && BrowserNativeUI.menu(Self.menu).id == 1)
        #expect(BrowserNativeUI.fileChooser(BrowserFileChooser(id: 2, mode: .save)).refusal == .dismiss)
        #expect(BrowserNativeUI.permission(BrowserPermission(id: 3, origin: "o", kinds: [])).refusal == .dismiss)
    }

    @Test func aMenuReplacingAPendingPermissionDismissesIt() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        source.emit(.permission(BrowserPermission(id: 3, origin: "o", kinds: ["camera"])), to: Self.tab)
        await waitUntil { model.pendingNativeUI != nil }
        source.emit(.menu(Self.menu), to: Self.tab)
        await waitUntil { model.pendingNativeUI == .menu(Self.menu) }
        #expect(await poll { source.nativeAnswers.count == 1 })
        #expect(source.nativeAnswers.first == BrowserNativeAnswerParams(tabID: Self.tab, id: 3, answer: .dismiss))
        await model.stop()
    }

    @Test func aStopWhilePendingClearsWithoutAnsweringAndLaterAnswersAreNoOps() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        source.emit(.menu(Self.menu), to: Self.tab)
        await waitUntil { model.pendingNativeUI != nil }
        await model.stop()
        #expect(model.pendingNativeUI == nil)
        model.answer(1, with: .index(0))
        source.emit(.menu(Self.menu), to: Self.tab)
        await drain()
        #expect(model.pendingNativeUI == nil && source.nativeAnswers.isEmpty)
    }

    @Test func anAnswerAfterACancellationIsANoOp() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        source.emit(.menu(Self.menu), to: Self.tab)
        await waitUntil { model.pendingNativeUI != nil }
        source.emit(.nativeCancelled(1), to: Self.tab)
        await waitUntil { model.pendingNativeUI == nil }
        model.answer(1, with: .index(0))
        await drain()
        #expect(source.nativeAnswers.isEmpty)
        await model.stop()
    }

    @Test func aFailedAnswerIsLoggedAndTheRequestStaysCleared() async {
        let (source, key) = fixture(context: 5)
        source.answerError = ProtocolError(code: .notFound, message: "gone")
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        source.emit(.menu(Self.menu), to: Self.tab)
        await waitUntil { model.pendingNativeUI != nil }
        model.answer(1, with: .index(0))
        #expect(await poll { source.nativeAnswers.count == 1 })
        #expect(model.pendingNativeUI == nil)
        await model.stop()
    }

    @Test func aLinkChangeBeforeTheFirstAttachDoesNotAttachTwice() async {
        let (source, key) = fixture()
        let (signal, open) = AsyncStream.makeStream(of: Void.self)
        let gate = Task<Void, Never> { for await _ in signal {} }
        let model = BrowserTabModel(key: key, source: source, topic: SessionTopic(FakeTopics(), session: key.session))
        model.start(after: gate)
        await drain()
        source.linkGeneration += 1
        await drain()
        #expect(source.viewerAttaches.isEmpty, "still behind the join gate")
        open.finish()
        #expect(await poll { source.viewerAttaches == [true] })
        await drain()
        #expect(source.viewerAttaches == [true], "got \(source.viewerAttaches) \(model.viewerSends)")
        await model.stop()
    }

    @Test func doubleStartAndStopAttachAndDetachOnce() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        await model.stop()
        await model.stop()
        #expect(source.viewerAttaches == [true, false])
        #expect(model.viewerSends == [true, false])
    }

    @Test func aStopWhileTheAttachIsInFlightIsBoundedAndStillDetaches() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.farewellLimit = .milliseconds(50)
        source.holdsViewer = true
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        let started = ContinuousClock.now
        await model.stop()
        #expect(ContinuousClock.now - started < TestTiming.prompt, "the held attach hangs until released")
        #expect(source.viewerAttaches == [true, false])
        source.releaseViewer()
    }

    @Test func aLinkChangeThenStopNeverAttachesAfterTheDetach() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        source.linkGeneration += 1
        await model.stop()
        await drain()
        #expect(source.viewerAttaches.last == false)
        #expect(source.viewerAttaches.filter { !$0 }.count == 1)
    }

    @Test func severalLinkBumpsCoalesceTheReattach() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        for _ in 0..<5 { source.linkGeneration += 1 }
        #expect(await poll { source.viewerAttaches.count >= 2 })
        await drain()
        #expect(source.viewerAttaches.count <= 3, "bumps coalesce: at most one re-attach in flight plus one pending")
        #expect(source.viewerAttaches.allSatisfy { $0 })
        await model.stop()
    }

    @Test func aRemovedTabClearsWhatWasPendingWithoutAnswering() async {
        let (source, key) = fixture(context: 5)
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        source.emit(.menu(Self.menu), to: Self.tab)
        await waitUntil { model.pendingNativeUI != nil }
        source.removeTab(key)
        await waitUntil { model.pendingNativeUI == nil }
        #expect(source.nativeAnswers.isEmpty)
        await model.stop()
    }
}
