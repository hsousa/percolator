import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// #417: a `BrowserTabModel` for a tab's inspector surface (`BrowserTabKey.surface == .inspector`) shows the inspector's
/// context and names its surface on every request; the page's requests stay untagged.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserTabModelInspectorTests {
    static let tab = BrowserTabID(host: Fixtures.host, local: "b")

    private func fixture(page: UInt32? = 5, inspector: BrowserInspector? = BrowserInspector(contextID: 9)) -> (FakeBrowserTabSource, BrowserTabKey) {
        let source = FakeBrowserTabSource()
        var session = Fixtures.session("main", in: Fixtures.project())
        session.browserTabs = [BrowserTab(id: Self.tab, url: "https://a.test/", contextID: page, inspector: inspector)]
        source.sessions[session.id] = session
        return (source, BrowserTabKey(session: session.id, tab: Self.tab, surface: .inspector))
    }

    private func page(of key: BrowserTabKey) -> BrowserTabKey { BrowserTabKey(session: key.session, tab: key.tab) }

    private func geometry(_ w: Int) -> BrowserGeometryParams {
        BrowserGeometryParams(tabID: Self.tab, w: w, h: 300, scale: 2, x: 10, y: 20, below: 3)
    }

    private func poll(_ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if condition() { return true }
            do { try await Task.sleep(for: .milliseconds(5)) } catch { break }
        }
        return condition()
    }

    @Test func aPageKeyIsThePageSurface() {
        let key = BrowserTabKey(session: SessionID(host: Fixtures.host, local: "s"), tab: Self.tab)
        #expect(key.surface == .page)
        #expect(key != BrowserTabKey(session: key.session, tab: key.tab, surface: .inspector), "one model per surface")
    }

    @Test func theInspectorModelShowsTheInspectorsContext() async {
        let (source, key) = fixture()
        let inspector = BrowserTabModel(key: key, source: source)
        let pageModel = BrowserTabModel(key: page(of: key), source: source)
        #expect(inspector.contextID == 9)
        #expect(pageModel.contextID == 5)
        source.setInspector(BrowserInspector(contextID: nil), of: key)
        #expect(inspector.contextID == nil, "open, no context reported yet")
        source.setInspector(nil, of: key)
        #expect(inspector.contextID == nil)
        #expect(pageModel.contextID == 5)
    }

    @Test func everyRequestNamesTheInspectorSurface() async throws {
        let (source, key) = fixture()
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        model.setGeometry(geometry(400))
        model.send(.mouse(try .init(phase: .down, x: 1, y: 1)))
        model.setFocus(true)
        await model.settle()
        #expect(source.geometries.map(\.surface) == [.inspector])
        #expect(!source.inputSurfaces.isEmpty)
        #expect(source.inputSurfaces.allSatisfy { $0 == .inspector })
        await model.stop()
        #expect(source.viewerSurfaces == [.inspector, .inspector])
        #expect(source.inputSurfaces.allSatisfy { $0 == .inspector }, "closing inputs (mouse up, blur) too")
        #expect(source.inputs.contains { $0["type"] == "mouse" && $0["phase"] == "up" })
    }

    @Test func thePageModelSendsNoSurface() async throws {
        let (source, key) = fixture()
        let model = BrowserTabModel(key: page(of: key), source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        model.setGeometry(geometry(400))
        model.send(.mouse(try .init(phase: .down, x: 1, y: 1)))
        await model.settle()
        await model.stop()
        #expect(source.geometries.map(\.surface) == [nil])
        #expect(source.inputSurfaces.allSatisfy { $0 == nil })
        #expect(source.viewerSurfaces == [nil, nil])
    }

    @Test func viewerEventsComeFromTheInspectorsStream() async {
        let (source, key) = fixture()
        let model = BrowserTabModel(key: key, source: source)
        var keys: [BrowserHostKeyUnhandled] = []
        model.onKeyUnhandled = { keys.append($0) }
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        source.emit(.cursor(4), to: Self.tab)
        source.emit(.cursor(3), to: Self.tab, surface: .inspector)
        await waitUntil { model.cursor == 3 }
        let chord = BrowserHostKeyUnhandled(code: 34, chars: "i", mods: 12)
        source.emit(.keyUnhandled(chord), to: Self.tab, surface: .inspector)
        #expect(await poll { keys == [chord] })
        await model.stop()
    }

    /// The inspector has no native UI: a stray request is never presented (the page's surface owns native UI).
    @Test func theInspectorPresentsNoNativeUI() async {
        let (source, key) = fixture()
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        #expect(await poll { source.viewerAttaches == [true] })
        source.emit(.permission(BrowserPermission(id: 1, origin: "https://a.test", kinds: ["camera"])), to: Self.tab, surface: .inspector)
        source.emit(.cursor(2), to: Self.tab, surface: .inspector)
        await waitUntil { model.cursor == 2 }
        #expect(model.pendingNativeUI == nil)
        await model.stop()
    }

    /// The daemon closed the inspector (crash, host restart): its context goes, queued input is dropped, nothing is
    /// sent to a surface that no longer exists.
    @Test func aClosedInspectorDropsItsQueuedInput() async throws {
        let (source, key) = fixture()
        let model = BrowserTabModel(key: key, source: source)
        model.start()
        source.holdsInput = true
        model.send(.mouse(try .init(phase: .down, x: 1, y: 1)))
        #expect(await poll { source.inputs.count == 1 })
        model.send(.mouse(try .init(phase: .up, x: 1, y: 1)))
        source.setInspector(nil, of: key)
        await waitUntil { model.contextID == nil }
        source.holdsInput = false
        source.releaseInput()
        await model.settle()
        #expect(source.inputs.count == 1)
        model.send(.mouse(try .init(phase: .down, x: 1, y: 1)))
        await model.settle()
        #expect(source.inputs.count == 1, "nothing without a context")
        await model.stop()
    }
}
