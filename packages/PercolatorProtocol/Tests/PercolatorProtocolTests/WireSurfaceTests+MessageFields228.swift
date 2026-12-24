import Foundation
@testable import PercolatorProtocol

/// Version 228's message field pins (#1565): 227's plus a project's panel settings and the request that changes one.
extension WireSurfaceTests {
    static let messageFieldSurfaces228: [String: [String]] = messageFieldSurfaces227.merging([
        "PanelSettings": ["every", "props", "refresh"],
        "PanelSettingLayers": ["shared", "sharedApplied", "user", "userApplied"],
        "ProjectSettingsPanels": ["entries", "localFileTracked", "panels", "sharedAvailable"],
        "ProjectUserSettingsPanels": ["panels"],
        "SetPanelSettingParams": ["field", "panel", "projectID", "shared", "user"],
        "PanelSettingField": ["every", "props.a", "refresh"],
    ]) { $1 }

    /// The keys of 228's new and changed types, every new field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields228() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let settings = PanelSettings(refresh: .always, every: 30, props: ["a": .bool(true)])
        let layers = PanelSettingLayers(user: settings, shared: settings)
        let params = SetPanelSettingParams(
            projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"), panel: "prs", field: .every, user: .int(30), shared: .unset)
        return try [
            "PanelSettings": keys(settings), "PanelSettingLayers": keys(layers),
            "ProjectSettingsPanels": keys(ProjectSettings(panels: ["prs": layers])),
            "ProjectUserSettingsPanels": keys(ProjectUserSettings(panels: ["prs": settings])), "SetPanelSettingParams": keys(params),
            "PanelSettingField": [PanelSettingField.every, .prop("a"), .refresh].map(\.rawValue),
        ]
    }
}
