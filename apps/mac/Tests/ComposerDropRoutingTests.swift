import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Percolator_Dev

/// A drag as AppKit hands it to a destination: a pasteboard, the pointer (window coordinates) and the source's mask.
@MainActor final class RoutingDraggingInfo: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    var draggingLocation: NSPoint
    var draggingSourceOperationMask: NSDragOperation
    weak var window: NSWindow?

    init(_ pasteboard: NSPasteboard, at location: NSPoint, mask: NSDragOperation = .every, window: NSWindow?) {
        draggingPasteboard = pasteboard
        draggingLocation = location
        draggingSourceOperationMask = mask
        self.window = window
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    func resetSpringLoading() {}
}

@MainActor func routingTestBoard() -> NSPasteboard {
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("percolator-test-\(UUID().uuidString)"))
    pasteboard.clearContents()
    return pasteboard
}

/// Which view takes a drag over an agent's composer in the real workspace (#450). AppKit's drag lookup
/// (`-[NSWindow _findDragTargetFrom:]`, private) matches a view's registered types by conformance, so any SwiftUI drop
/// destination (SwiftUI registers `public.data` and `public.item`, whatever the payload) takes a Finder file drag when
/// it is in front of the composer's drop target, and declines it: nothing attached. Which platform view SwiftUI puts in
/// front isn't ours to fix, so the workspace's destination is enabled only while the window drags a tab.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ComposerDropRoutingTests {
    nonisolated static let findSelector = Selector(("_findDragTargetFrom:"))
    nonisolated static let hasLookup = NSWindow.instancesRespond(to: findSelector)
    static let tabType = NSPasteboard.PasteboardType(UTType.percolatorSurface.identifier)

    static let promiseTypes = [
        "com.apple.NSFilePromiseItemMetaData", "com.apple.pasteboard.promised-file-name",
        "com.apple.pasteboard.promised-suggested-file-name", "com.apple.pasteboard.promised-file-content-type",
        "Apple files promise pasteboard type", "com.apple.pasteboard.NSFilePromiseID", "NSPromiseContentsPboardType",
        "com.apple.pasteboard.promised-file-url",
    ].map { NSPasteboard.PasteboardType($0) }

    /// The view AppKit gives a drag at `point` (window coordinates) carrying `pasteboard`'s types.
    static func dragTarget(in window: NSWindow, at point: NSPoint, pasteboard: NSPasteboard) -> NSView? {
        typealias Find = @convention(c) (AnyObject, Selector, AnyObject) -> AnyObject?
        let find = unsafeBitCast(window.method(for: findSelector), to: Find.self)
        return find(window, findSelector, RoutingDraggingInfo(pasteboard, at: point, window: window)) as? NSView
    }

    static func views(in root: NSView) -> [NSView] {
        var all: [NSView] = [], stack = [root]
        while let view = stack.popLast() {
            all.append(view)
            stack.append(contentsOf: view.subviews)
        }
        return all
    }

    static func isComposerDropView(_ view: NSView?) -> Bool {
        view.map { NSStringFromClass(type(of: $0)).hasSuffix("ComposerDropTarget8DropView") } ?? false
    }

    /// Whether `view` takes a drag of `type` the way AppKit decides it: a registered type the dragged one conforms to.
    static func accepts(_ view: NSView, _ type: UTType) -> Bool {
        view.registeredDraggedTypes.contains { UTType($0.rawValue).map { type.conforms(to: $0) } ?? false }
    }

    /// The views under `rect`'s centre (window coordinates) wider than it that take drags: workspace-wide destinations,
    /// not the composer's own views (its drop target, the field behind it).
    static func wideDestinations(over rect: NSRect, in window: NSWindow) -> [NSView] {
        guard let root = window.contentView else { return [] }
        let center = NSPoint(x: rect.midX, y: rect.midY)
        return views(in: root).filter { view in
            let frame = view.convert(view.bounds, to: nil)
            return frame.contains(center) && !rect.insetBy(dx: -1, dy: -1).contains(frame) && !view.registeredDraggedTypes.isEmpty
        }
    }

    /// A scene whose tab drags start without a real mouse and never end by the watchdog.
    static func scene() -> SceneModel {
        let scene = SceneModel()
        scene.mouseIsDown = { true }
        scene.tabDragWatchInterval = .seconds(3600)
        return scene
    }

    /// Waits until `condition` holds (SwiftUI applies a state change on its next update); the test's time limit bounds it.
    static func eventually(_ condition: () -> Bool) async throws -> Bool {
        await waitFor { condition() }
    }

    /// The real workspace with an agent tab in its main region, in a window; returns once the composer is on screen.
    /// The session comes from a connected host's store (the workspace's surfaces read it there, #634); the caller stops
    /// the hosts.
    static func workspace(scene: SceneModel) async throws -> (NSWindow, NSView, NSRect, AppModel) {
        let session = BrowserSceneTests.session(layout: SessionLayout(main: [.agent(BrowserSceneTests.agent)]))
        let link = WorkspaceBodyRunTests.Link(session: session)
        let model = AppModel(
            options: HostScopeFixtures.options(), hosts: HostScopeFixtures.hosts(local: WorkspaceBodyRunTests.Connector(link: link)))
        model.hosts.startAll()
        _ = await HostScopeFixtures.eventually { model.store.session(session.id) != nil }
        guard let stored = model.store.session(session.id) else {
            await model.hosts.stopAll()
            throw CancellationError()
        }
        let facts = WorkspaceFacts(session: stored, projects: model.store.projects, providers: [])
        let frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let hosting = NSHostingView(rootView: SessionWorkspaceView(facts: facts, scene: scene, host: model.local).environment(model))
        hosting.frame = frame
        let window = TestWindow(size: frame.size)
        window.contentView = hosting
        window.show()
        var composer: NSView?
        _ = try await eventually {
            composer = views(in: hosting).first { isComposerDropView($0) && $0.bounds.width > 0 }
            return composer != nil
        }
        guard let composer else {
            close(window)
            await model.hosts.stopAll()
            throw CancellationError()
        }
        return (window, composer, composer.convert(composer.bounds, to: nil), model)
    }

    /// Runs `body` over `workspace(scene:)`; the window closes and the hosts stop however `body` ends.
    static func withWorkspace(
        scene: SceneModel, _ body: @MainActor (NSWindow, NSView, NSRect) async throws -> Void
    ) async throws {
        let (window, composer, rect, model) = try await workspace(scene: scene)
        do {
            try await body(window, composer, rect)
        } catch {
            close(window)
            await model.hosts.stopAll()
            throw error
        }
        close(window)
        await model.hosts.stopAll()
    }

    static func close(_ window: NSWindow) {
        window.contentView = NSView(frame: window.frame)
        window.close()
    }

    @Test(.enabled(if: ComposerDropRoutingTests.hasLookup, "AppKit has no _findDragTargetFrom:"))
    func fileDragsOverTheComposerGoToItsDropTargetAndTabDragsToTheWorkspace() async throws {
        let scene = Self.scene()
        try await Self.withWorkspace(scene: scene) { window, composer, rect async throws in
            let files = routingTestBoard()
            defer { files.releaseGlobally() }
            files.writeObjects([URL(fileURLWithPath: "/tmp/a.txt") as NSURL])
            for fraction in [0.05, 0.3, 0.6, 0.95] {
                let point = NSPoint(x: rect.minX + rect.width * fraction, y: rect.midY)
                let target = Self.dragTarget(in: window, at: point, pasteboard: files)
                #expect(target === composer, "a file drag at \(fraction) of the composer goes to \(target.map { String(describing: type(of: $0)) } ?? "nil")")
            }

            // While a tab is dragged, a tab over the composer is the workspace's (moves the tab, #265), never the composer's.
            scene.beginTabDrag(.diff, from: .main)
            defer { scene.endTabDrag() }
            let tab = routingTestBoard()
            defer { tab.releaseGlobally() }
            // What a real tab drag carries (VM, macOS 27): a `.data` transfer also promises a file.
            for type in [Self.tabType] + Self.promiseTypes { tab.setData(Data("{}".utf8), forType: type) }
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let surface = try #require(UTType(Self.tabType.rawValue))
            #expect(try await Self.eventually { Self.wideDestinations(over: rect, in: window).contains { Self.accepts($0, surface) } })
            #expect(try await Self.eventually { Self.dragTarget(in: window, at: center, pasteboard: tab) != nil })
            #expect(!Self.isComposerDropView(Self.dragTarget(in: window, at: center, pasteboard: tab)))
            // Over the field too: a view that wins the lookup and declines the tab swallows the release.
            for fraction in [0.05, 0.3, 0.6, 0.95] {
                let point = NSPoint(x: rect.minX + rect.width * fraction, y: rect.midY)
                let target = Self.dragTarget(in: window, at: point, pasteboard: tab)
                let frame = target.map { $0.convert($0.bounds, to: nil) }
                #expect(
                    frame.map { !rect.insetBy(dx: -1, dy: -1).contains($0) } == true,
                    "a tab drag at \(fraction) of the composer goes to \(target.map { String(describing: type(of: $0)) } ?? "nil")")
            }
        }
    }

    /// Whatever order SwiftUI gives its platform views, nothing wider than the composer under it takes a file or image
    /// drag; the workspace's tab destination exists only while a tab is dragged, and goes again when the drag ends.
    @Test func noWorkspaceWideDestinationUnderTheComposerTakesFilesOrImages() async throws {
        let scene = Self.scene()
        try await Self.withWorkspace(scene: scene) { window, _, rect async throws in
            @MainActor func check(_ phase: String) {
                for view in Self.wideDestinations(over: rect, in: window) {
                    #expect(!Self.accepts(view, .fileURL), "\(phase): \(type(of: view)) takes a file drag over the composer")
                    #expect(!Self.accepts(view, .png), "\(phase): \(type(of: view)) takes an image drag over the composer")
                }
            }
            check("idle")

            scene.beginTabDrag(.diff, from: .main)
            let surface = try #require(UTType(Self.tabType.rawValue))
            #expect(
                try await Self.eventually { Self.wideDestinations(over: rect, in: window).contains { Self.accepts($0, surface) } },
                "a tab drag finds the workspace's destination over the composer")
            scene.endTabDrag()
            #expect(try await Self.eventually { !Self.wideDestinations(over: rect, in: window).contains { Self.accepts($0, surface) } })
            check("after a tab drag")
        }
    }
}
