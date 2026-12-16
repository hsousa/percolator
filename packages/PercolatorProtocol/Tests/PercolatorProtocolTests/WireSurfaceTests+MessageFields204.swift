import Foundation
@testable import PercolatorProtocol

/// Version 204's message field pins (#1418): 203's plus the panel tabs a connection shows and the panel refresh overrides.
extension WireSurfaceTests {
    static let messageFieldSurfaces204: [String: [String]] = messageFieldSurfaces203.merging([
        "SessionVisibleParams": ["panelTabIDs", "sessionIDs"],
        "HostSettings": [
            "appleModelAvailable", "autoName", "browserPublicSites", "keepAwake", "maxLiveChildren", "name", "panelRefresh", "planApproval",
            "pushAwayAfterMinutes", "pushLockCountsAsAway", "simulatorServices", "userShimsInstalled", "xcslotShims", "xcslotSimBootCap",
            "xcslotSimBootCapAuto", "xcslotSimIdleShutdownMinutes", "xcslotSimIsolation",
        ],
    ]) { _, added in added }

    /// The keys of 204's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields204() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let service = SimulatorServicesState.Service(
            id: "g", name: "G", effect: "e", memoryMB: 1, running: true, source: .shared, notInRuntime: ["l"], global: false, shared: true)
        var settings = HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true, planApproval: .allow, maxLiveChildren: 8,
            xcslotSimIsolation: true, xcslotSimIdleShutdownMinutes: 20, xcslotSimBootCap: 4, xcslotSimBootCapAuto: 2,
            simulatorServices: [service], keepAwake: true, panelRefresh: ["prs": .always])
        settings.userShimsInstalled = true
        settings.appleModelAvailable = true
        settings.browserPublicSites = .allow
        settings.name = "Studio"
        settings.pushAwayAfterMinutes = 2
        settings.pushLockCountsAsAway = true
        let visible = SessionVisibleParams(sessionIDs: [session.id], panelTabIDs: [PanelTabID(host: session.id.host, local: "pn")])
        return try ["HostSettings": keys(settings), "SessionVisibleParams": keys(visible)]
    }
}
