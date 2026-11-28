import Foundation
@testable import PercolatorProtocol

/// Version 152's message field pins (#1069, ADR 0032): 151's plus the spawn plan types, `HostSettings.planApproval|maxLiveChildren`.
extension WireSurfaceTests {
    static let messageFieldSurfaces152: [String: [String]] = messageFieldSurfaces151.merging([
        "HostSettings": [
            "appleModelAvailable", "autoName", "browserPublicSites", "maxLiveChildren", "name", "planApproval", "userShimsInstalled",
            "xcslotShims", "xcslotSimIdleShutdownMinutes", "xcslotSimIsolation",
        ],
        "SpawnPlan": ["approvedBy", "id", "items", "mode", "requestedAt", "state", "summary"],
        "SpawnPlanItem": ["childID", "id", "model", "promptExcerpt", "provider", "purpose", "title", "workspace"],
        "SpawnPlanDraftItem": ["model", "projectRoot", "provider", "purpose", "title"],
        "SessionPlanParams": ["items", "mode", "sessionID", "summary"],
        "SpawnPending": ["itemID", "planID"],
        "SpawnPlanAnswerParams": ["answer", "itemIDs", "planID", "sessionID"],
        "ProjectPlanApprovalParams": ["projectID", "value"],
    ]) { _, added in added }

    /// The keys of 152's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields152() throws -> [String: [String]] {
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
        let draft = SpawnPlanDraftItem(title: "t", purpose: "p", provider: .codex, model: "m", projectRoot: true)
        return try [
            "HostSettings": keys(settings),
            "SpawnPlan": keys(SpawnPlanWireTests.plan),
            "SpawnPlanItem": keys(SpawnPlanWireTests.plan.items[0]),
            "SpawnPlanDraftItem": keys(draft),
            "SessionPlanParams": keys(SessionPlanParams(sessionID: Self.session.id, summary: "s", mode: .parallel, items: [draft])),
            "SpawnPending": keys(SpawnPending(planID: "p", itemID: "i")),
            "SpawnPlanAnswerParams": keys(SpawnPlanAnswerParams(sessionID: Self.session.id, planID: "p", answer: .allow, itemIDs: ["i"])),
            "ProjectPlanApprovalParams": keys(ProjectPlanApprovalParams(projectID: Self.project.id, value: .ask)),
        ]
    }
}
