import Foundation
@testable import PercolatorProtocol

/// Version 196's message field pins (#1382): 195's plus `project.settings`' params.
extension WireSurfaceTests {
    static let messageFieldSurfaces196: [String: [String]] = messageFieldSurfaces194.merging([
        "ProjectSettingsParams": ["changes", "sessionID", "shared"],
    ]) { _, added in added }

    /// The keys of 196's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields196() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        return [
            "ProjectSettingsParams": try keys(ProjectSettingsParams(sessionID: session, changes: [.tint: .remove], shared: true)),
        ]
    }
}
