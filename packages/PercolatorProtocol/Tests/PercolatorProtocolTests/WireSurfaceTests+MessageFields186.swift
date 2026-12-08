import Foundation
@testable import PercolatorProtocol

/// Version 186's message field pins (#1323): 185's plus `project.simulatorServices`' params,
/// `SimulatorServicesState.Service.global|shared` and `HostSettings.simulatorServices`.
extension WireSurfaceTests {
    static let messageFieldSurfaces186: [String: [String]] = messageFieldSurfaces185.merging([
        "ProjectSimulatorServicesParams": ["projectID", "set", "unset"],
        "SimulatorServicesState.Service": ["effect", "global", "id", "memoryMB", "name", "notInRuntime", "running", "shared", "source"],
        "HostSettings": [
            "appleModelAvailable", "autoName", "browserPublicSites", "maxLiveChildren", "name", "planApproval", "pushAwayAfterMinutes",
            "pushLockCountsAsAway", "simulatorServices", "userShimsInstalled", "xcslotShims", "xcslotSimBootCap", "xcslotSimBootCapAuto",
            "xcslotSimIdleShutdownMinutes", "xcslotSimIsolation",
        ],
    ]) { _, added in added }

    /// The keys of 186's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields186() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let service = SimulatorServicesState.Service(
            id: "g", name: "G", effect: "e", memoryMB: 1, running: true, source: .shared, notInRuntime: ["l"], global: false, shared: true)
        var settings = HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true, planApproval: .allow, maxLiveChildren: 8,
            xcslotSimIsolation: true, xcslotSimIdleShutdownMinutes: 20, xcslotSimBootCap: 4, xcslotSimBootCapAuto: 2,
            simulatorServices: [service])
        settings.userShimsInstalled = true
        settings.appleModelAvailable = true
        settings.browserPublicSites = .allow
        settings.name = "Studio"
        settings.pushAwayAfterMinutes = 2
        settings.pushLockCountsAsAway = true
        return try [
            "ProjectSimulatorServicesParams": keys(ProjectSimulatorServicesParams(
                projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"), set: ["g": true], unset: ["h"])),
            "SimulatorServicesState.Service": keys(service),
            "HostSettings": keys(settings),
        ]
    }
}
