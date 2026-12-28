import Foundation
@testable import PercolatorProtocol

/// Version 254's message field pins (#1666): 252's plus sleeping browser tabs.
extension WireSurfaceTests {
    static let messageFieldSurfaces254: [String: [String]] = messageFieldSurfaces252.merging([
        "BrowserSetKeepAwakeParams": ["keepAwake", "tabID"],
        "BrowserSleepPicture": ["data"],
        "BrowserTab": ((messageFieldSurfaces252["BrowserTab"] ?? []) + ["asleep", "keepAwake"]).sorted(),
        "HostSettings": ((messageFieldSurfaces252["HostSettings"] ?? []) + ["browserSleepTabs"]).sorted(),
    ]) { $1 }

    /// The keys of 254's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields254() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let tab = BrowserTab(id: browserTab, url: "u", asleep: true, keepAwake: true)
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, browserSleepTabs: true)
        return try [
            "BrowserSetKeepAwakeParams": keys(BrowserSetKeepAwakeParams(tabID: browserTab, keepAwake: true)),
            "BrowserSleepPicture": keys(BrowserSleepPicture(data: Data([1]))),
            "BrowserTab": Set(messageFields250()["BrowserTab"] ?? []).union(keys(tab)).sorted(),
            "HostSettings": Set(messageFields248()["HostSettings"] ?? []).union(keys(settings)).sorted(),
        ]
    }
}
