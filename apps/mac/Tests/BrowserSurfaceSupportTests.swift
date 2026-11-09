import AppKit
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

/// #323: geometry params, cursors, unhandled-key refeed, layer swaps, backend choice.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserSurfaceSupportTests {
    static let tab = BrowserTabID(host: HostID(rawValue: "h"), local: "b")

    @Test func geometryFromThePanesScreenRect() {
        let params = BrowserSurfaceGeometry.params(tab: Self.tab, screenRect: CGRect(x: 100.4, y: -50.6, width: 799.6, height: 600.2),
                                                   backing: 2, windowNumber: 42)
        #expect(params == BrowserGeometryParams(tabID: Self.tab, w: 800, h: 600, scale: 2, x: 100.4, y: -50.6, below: 42))
        #expect(BrowserSurfaceGeometry.params(tab: Self.tab, screenRect: CGRect(x: 0, y: 0, width: 0.4, height: 10), backing: 2, windowNumber: 1) == nil)
        let huge = BrowserSurfaceGeometry.params(tab: Self.tab, screenRect: CGRect(x: 2e6, y: -2e6, width: 20000, height: 30000), backing: 8, windowNumber: 0)
        #expect(huge == BrowserGeometryParams(tabID: Self.tab, w: 16384, h: 16384, scale: 4, x: 1_000_000, y: -1_000_000, below: nil))
        #expect(BrowserSurfaceGeometry.params(tab: Self.tab, screenRect: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10), backing: 2, windowNumber: 1) == nil)
    }

    @Test func cursorTypesMapToSystemCursors() {
        #expect(BrowserCursor.cursor(for: 0) == .arrow)
        #expect(BrowserCursor.cursor(for: 2) == .pointingHand)
        #expect(BrowserCursor.cursor(for: 3) == .iBeam)
        #expect(BrowserCursor.cursor(for: 1) == .crosshair)
        #expect(BrowserCursor.cursor(for: 41) == .openHand && BrowserCursor.cursor(for: 42) == .closedHand)
        #expect(BrowserCursor.cursor(for: 999) == .arrow)
    }

    @Test func theWholeCursorTable() {
        let table: [(Int, NSCursor)] = [
            (0, .arrow), (1, .crosshair), (2, .pointingHand), (3, .iBeam), (4, .arrow), (5, .arrow),
            (6, .resizeLeftRight), (13, .resizeLeftRight), (15, .resizeLeftRight), (18, .resizeLeftRight),
            (7, .resizeUpDown), (10, .resizeUpDown), (14, .resizeUpDown), (19, .resizeUpDown),
            (30, .iBeamCursorForVerticalLayout), (32, .contextualMenu), (33, .dragLink),
            (35, .operationNotAllowed), (38, .operationNotAllowed), (46, .operationNotAllowed),
            (36, .dragCopy), (48, .dragCopy), (41, .openHand), (42, .closedHand),
            (8, .arrow), (31, .arrow), (34, .arrow), (37, .arrow), (-1, .arrow),
        ]
        for (type, cursor) in table {
            #expect(BrowserCursor.cursor(for: type) == cursor, "cef cursor \(type)")
        }
    }

    @Test func anUnhandledKeyBecomesAKeyDownForTheMenus() throws {
        #expect(BrowserKeyRefeed.flags(15) == [.shift, .control, .option, .command])
        let event = try #require(BrowserKeyRefeed.event(BrowserHostKeyUnhandled(code: 17, chars: "t", mods: 8), windowNumber: 3))
        #expect(event.type == .keyDown && event.keyCode == 17 && event.characters == "t" && event.charactersIgnoringModifiers == "t")
        #expect(event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command && event.windowNumber == 3)
    }

    @Test func layerSwaps() {
        #expect(BrowserLayerPlan.change(from: nil, to: nil) == .none)
        #expect(BrowserLayerPlan.change(from: nil, to: 5) == .show(5))
        #expect(BrowserLayerPlan.change(from: 5, to: 5) == .none)
        #expect(BrowserLayerPlan.change(from: 5, to: 6) == .show(6))
        #expect(BrowserLayerPlan.change(from: 5, to: nil) == .clear)
    }

    @Test func theHostViewIsLocalAndOptIn() {
        #expect(BrowserBackend.defaultsKey == "browserHostView")
        #expect(BrowserBackend.usesHost(isLocal: true, enabled: true))
        #expect(!BrowserBackend.usesHost(isLocal: true, enabled: false))
        #expect(!BrowserBackend.usesHost(isLocal: false, enabled: true), "remote hosts get the media view, not the local host's")
        #expect(BrowserBackend.kind(isLocal: false, enabled: true) == .remoteMedia)
        #expect(BrowserBackend.kind(isLocal: false, enabled: false) == .webView)
        #expect(BrowserBackend.kind(isLocal: true, enabled: true) == .localHost)
        #expect(BrowserBackend.kind(isLocal: true, enabled: false) == .webView)
    }
}
