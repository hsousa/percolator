import Foundation
@testable import PercolatorProtocol

/// Version 161's message field pins (#1127): 160's plus `ClientActivityParams` and `HostSettings.pushAwayAfterMinutes|
/// pushLockCountsAsAway`.
extension WireSurfaceTests {
    static let messageFieldSurfaces161: [String: [String]] = messageFieldSurfaces160.merging([
        "HostSettings": [
            "appleModelAvailable", "autoName", "browserPublicSites", "maxLiveChildren", "name", "planApproval", "pushAwayAfterMinutes",
            "pushLockCountsAsAway", "userShimsInstalled", "xcslotShims", "xcslotSimIdleShutdownMinutes", "xcslotSimIsolation",
        ],
        "ClientActivityParams": ["idleSeconds", "notificationsAllowed", "state"],
    ]) { _, added in added }

    /// The keys of 161's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields161() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        var settings = HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true, planApproval: .allow, maxLiveChildren: 8,
            xcslotSimIsolation: true, xcslotSimIdleShutdownMinutes: 20)
        settings.userShimsInstalled = true
        settings.appleModelAvailable = true
        settings.browserPublicSites = .allow
        settings.name = "Studio"
        settings.pushAwayAfterMinutes = 2
        settings.pushLockCountsAsAway = true
        let activity = ClientActivityParams(state: .idle, idleSeconds: 30, notificationsAllowed: false)
        return try ["HostSettings": keys(settings), "ClientActivityParams": keys(activity)]
    }
}
