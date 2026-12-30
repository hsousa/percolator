import Foundation
@testable import PercolatorProtocol

/// Version 261's message field pins (#1680): 260's plus the person holding a browser tab.
extension WireSurfaceTests {
    static let messageFieldSurfaces261: [String: [String]] = messageFieldSurfaces260.merging([
        "BrowserSetHeldParams": ["held", "tabID"],
        "BrowserCdpParams": ["method", "params", "reads", "tabID"],
        "BrowserTab": ((messageFieldSurfaces260["BrowserTab"] ?? []) + ["held"]).sorted(),
    ]) { $1 }

    /// The keys of 261's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields261() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "BrowserSetHeldParams": keys(BrowserSetHeldParams(tabID: browserTab, held: true)),
            "BrowserCdpParams": keys(BrowserCdpParams(tabID: browserTab, method: "A.b", params: .object([:]), reads: true)),
            "BrowserTab": Set(messageFields258()["BrowserTab"] ?? []).union(keys(BrowserTab(id: browserTab, url: "u", held: true))).sorted(),
        ]
    }
}
