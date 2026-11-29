import Foundation
@testable import PercolatorProtocol

/// Version 154's message field pins (#1011): 153's plus the UI-tests-on-this-screen choice and the user shims request.
extension WireSurfaceTests {
    static let messageFieldSurfaces154: [String: [String]] = messageFieldSurfaces153.merging([
        "ProjectUITestsScreenParams": ["allowed", "projectID"],
        "HostUserShimsParams": ["installed"],
    ]) { _, added in added }

    /// The keys of 154's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields154() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return [
            "ProjectUITestsScreenParams": try keys(ProjectUITestsScreenParams(projectID: Self.project.id, allowed: true)),
            "HostUserShimsParams": try keys(HostUserShimsParams(installed: true)),
        ]
    }
}
