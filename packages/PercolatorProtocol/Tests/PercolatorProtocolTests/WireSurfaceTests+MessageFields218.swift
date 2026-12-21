import Foundation
@testable import PercolatorProtocol

/// Version 218's message field pins (#1486, ADR 0055): 216's (217 added none) plus `PanelProp`, `PanelInfo.propFields|propValues`,
/// `HostSettings.panelProps` and `PanelOverrides.props`.
extension WireSurfaceTests {
    static let messageFieldSurfaces218: [String: [String]] = messageFieldSurfaces216.merging([
        "PanelProp": ["ask", "default", "help", "kind", "label", "name", "options"],
        "PanelInfo": [
            "approval", "capabilities", "error", "folder", "lastRun", "name", "needsApproval", "propFields", "propValues", "props", "refresh",
            "shadows", "source", "symbol", "title",
        ],
        "PanelOverrides": ["every", "props", "refresh"],
        "HostSettings": [
            "appleModelAvailable", "autoName", "browserPublicSites", "keepAwake", "maxLiveChildren", "name", "panelEvery", "panelProps",
            "panelRefresh", "planApproval", "projectPanels", "pushAwayAfterMinutes", "pushLockCountsAsAway", "simulatorServices",
            "userShimsInstalled", "xcslotShims", "xcslotSimBootCap", "xcslotSimBootCapAuto", "xcslotSimIdleShutdownMinutes", "xcslotSimIsolation",
        ],
    ]) { _, added in added }

    /// The keys of 218's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields218() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let prop = PanelProp(
            name: "p", defaultValue: .string("a"), kind: .picker, ask: true, label: "l", help: "h", options: [PanelOption(value: "a", title: "A")])
        let date = Date(timeIntervalSince1970: 0)
        let info = PanelInfo(
            name: "n", title: "t", symbol: "s", source: .project, folder: "/f", error: "e", needsApproval: true, props: ["p": .string("a")],
            shadows: .host, refresh: PanelRefreshInfo(every: 30, hidden: .paused), lastRun: PanelLastRun(at: date),
            approval: PanelApproval(panel: "n", path: "/f", hash: "h"), capabilities: [], propFields: [prop],
            propValues: ["p": .string("a")])
        let values: [String: [String: JSONValue]] = ["n": ["p": .string("a")]]
        let overrides = PanelOverrides(refresh: ["p": .always], every: ["p": 30], props: values)
        let service = SimulatorServicesState.Service(
            id: "g", name: "G", effect: "e", memoryMB: 1, running: true, source: .shared, notInRuntime: ["l"], global: false, shared: true)
        let settings = HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true, userShimsInstalled: true, appleModelAvailable: true,
            planApproval: .allow, maxLiveChildren: 8, browserPublicSites: .allow, name: "Studio", xcslotSimIsolation: true,
            xcslotSimIdleShutdownMinutes: 20, pushAwayAfterMinutes: 2, pushLockCountsAsAway: true, xcslotSimBootCap: 4, xcslotSimBootCapAuto: 2,
            simulatorServices: [service], keepAwake: true, panelRefresh: ["prs": .always], panelEvery: ["prs": 30],
            projectPanels: ["p": overrides], panelProps: values)
        return try ["PanelProp": keys(prop), "PanelInfo": keys(info), "PanelOverrides": keys(overrides), "HostSettings": keys(settings)]
    }
}
