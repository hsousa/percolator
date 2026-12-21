import Foundation
@testable import PercolatorProtocol

/// Version 84's message field pins (#416): 83's plus `BrowserTab.inspector` (`BrowserInspector`) and `surface` on the
/// surface-addressed browser requests and `browser.viewer`.
extension WireSurfaceTests {
    static let messageFieldSurfaces84: [String: [String]] = messageFieldSurfaces83.merging([
        "BrowserTab": ["agentActive", "appearance", "canGoBack", "canGoForward", "contextID", "favicon", "id", "inspector", "loading", "title",
                       "url", "viewport"],
        "BrowserInspector": ["contextID"],
        "BrowserGeometryParams": ["below", "h", "scale", "surface", "tabID", "w", "x", "y"],
        "BrowserInputParams": ["args", "remote", "surface", "tabID"],
        "BrowserViewerAttachParams": ["attached", "surface", "tabID"],
        "BrowserMediaAttachParams": ["codecs", "maxFps", "maxPixels", "surface", "tabID"],
        "BrowserViewerEvent.cursor": ["cursor", "kind", "sessionID", "surface", "tabID"],
        "BrowserViewerEvent.caret": ["caret", "kind", "sessionID", "surface", "tabID"],
        "BrowserViewerEvent.keyUnhandled": ["keyUnhandled", "kind", "sessionID", "surface", "tabID"],
    ]) { _, added in added }

    /// The keys of 84's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields84() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let remote = BrowserRemoteInput.mouse(.init(type: .move, button: .none, x: 0, y: 0, clicks: 0, modifiers: 0))
        let caret = BrowserCaret(x: 1, y: 2, w: 3, h: 4, sel: BrowserTextRange(location: 0, length: 1), marked: BrowserTextRange(location: 0, length: 1))
        func event(_ kind: BrowserViewerKind) -> BrowserViewerEvent {
            BrowserViewerEvent(sessionID: Self.session.id, tabID: Self.browserTab, kind: kind, surface: .inspector)
        }
        return try [
            "BrowserTab": keys(BrowserTab(id: Self.browserTab, url: "u", title: "t", loading: true, canGoBack: true, canGoForward: false,
                                          contextID: 1, viewport: BrowserViewport(w: 1, h: 2, scale: 2), agentActive: true, appearance: .dark,
                                          favicon: BrowserFaviconWireTests.png, inspector: BrowserInspector(contextID: 2))),
            "BrowserInspector": keys(BrowserInspector(contextID: 2)),
            "BrowserGeometryParams": keys(BrowserGeometryParams(tabID: Self.browserTab, w: 1, h: 2, scale: 2, x: 3, y: 4, below: 5, surface: .inspector)),
            "BrowserInputParams": keys(BrowserInputParams(tabID: Self.browserTab, args: ["a": "b"], remote: remote, surface: .inspector)),
            "BrowserViewerAttachParams": keys(BrowserViewerAttachParams(tabID: Self.browserTab, attached: true, surface: .inspector)),
            "BrowserMediaAttachParams": keys(BrowserMediaAttachParams(tabID: Self.browserTab, maxPixels: 4096, maxFps: 30, codecs: [.h264],
                                                                      surface: .inspector, stills: true)),
            "BrowserViewerEvent.cursor": keys(event(.cursor(1))),
            "BrowserViewerEvent.caret": keys(event(.caret(caret))),
            "BrowserViewerEvent.keyUnhandled": keys(event(.keyUnhandled(BrowserHostKeyUnhandled(code: 1, chars: "a", mods: 8)))),
        ]
    }
}
