import Foundation
@testable import PercolatorProtocol

/// Version 213's message field pins (#1429, Settings > Panels): 212's plus `panel.catalog`, the catalog fields of
/// `PanelInfo`, `PanelTrustParams.projectID`, and `HostSettings.panelEvery|projectPanels`.
extension WireSurfaceTests {
    static let messageFieldSurfaces213: [String: [String]] = messageFieldSurfaces212.merging([
        "PanelInfo": ["approval", "error", "folder", "lastRun", "name", "needsApproval", "props", "refresh", "shadows", "source", "symbol", "title"],
        "PanelCatalogParams": ["projectID"],
        "PanelTrustParams": ["hash", "panel", "projectID", "sessionID"],
        "PanelRefreshInfo": ["every", "hidden"],
        "PanelLastRun": ["at", "error", "milliseconds", "stderr"],
        "PanelOverrides": ["every", "refresh"],
        "HostSettings": [
            "appleModelAvailable", "autoName", "browserPublicSites", "keepAwake", "maxLiveChildren", "name", "panelEvery", "panelRefresh",
            "planApproval", "projectPanels", "pushAwayAfterMinutes", "pushLockCountsAsAway", "simulatorServices", "userShimsInstalled",
            "xcslotShims", "xcslotSimBootCap", "xcslotSimBootCapAuto", "xcslotSimIdleShutdownMinutes", "xcslotSimIsolation",
        ],
    ]) { _, added in added }

    /// The keys of 213's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields213() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let date = Date(timeIntervalSince1970: 0)
        let projectID = ProjectID(host: session.id.host, local: "p")
        let lastRun = PanelLastRun(at: date, milliseconds: 5, error: PanelRunError(message: "m", at: date), stderr: "e")
        let refresh = PanelRefreshInfo(every: 30, hidden: .paused)
        let info = PanelInfo(
            name: "n", title: "t", symbol: "s", source: .project, folder: "/f", error: "e", needsApproval: true, props: ["issue": .number(1)],
            shadows: .host, refresh: refresh, lastRun: lastRun, approval: PanelApproval(panel: "n", path: "/f", hash: "h", changed: false))
        var trust = PanelTrustParams(sessionID: session.id, panel: "p", hash: "h")
        trust.projectID = projectID
        let overrides = PanelOverrides(refresh: ["p": .always], every: ["p": 30])
        let service = SimulatorServicesState.Service(
            id: "g", name: "G", effect: "e", memoryMB: 1, running: true, source: .shared, notInRuntime: ["l"], global: false, shared: true)
        var settings = HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true, planApproval: .allow, maxLiveChildren: 8,
            xcslotSimIsolation: true, xcslotSimIdleShutdownMinutes: 20, xcslotSimBootCap: 4, xcslotSimBootCapAuto: 2,
            simulatorServices: [service], keepAwake: true, panelRefresh: ["prs": .always], panelEvery: ["prs": 30],
            projectPanels: ["p": overrides])
        settings.userShimsInstalled = true
        settings.appleModelAvailable = true
        settings.browserPublicSites = .allow
        settings.name = "Studio"
        settings.pushAwayAfterMinutes = 2
        settings.pushLockCountsAsAway = true
        return try [
            "PanelInfo": keys(info), "PanelCatalogParams": keys(PanelCatalogParams(projectID: projectID)), "PanelTrustParams": keys(trust),
            "PanelRefreshInfo": keys(refresh), "PanelLastRun": keys(lastRun), "PanelOverrides": keys(overrides), "HostSettings": keys(settings),
        ]
    }
}
