import Foundation
@testable import PercolatorProtocol

/// Version 151's message field pins (#1066): 150's plus the Xcode choice types.
extension WireSurfaceTests {
    static let messageFieldSurfaces151: [String: [String]] = messageFieldSurfaces150.merging([
        "ProjectXcodeParams": ["projectID", "xcode"],
        "SessionXcodeParams": ["sessionID", "xcode"],
        "XcodeList": ["xcodes"],
        "XcodeInstall": ["beta", "betaNumber", "build", "path", "selected", "version"],
    ]) { _, added in added }

    /// The keys of 151's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields151() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return [
            "ProjectXcodeParams": try keys(ProjectXcodeParams(projectID: Self.project.id, xcode: "27.2")),
            "SessionXcodeParams": try keys(SessionXcodeParams(sessionID: Self.session.id, xcode: "27C5050")),
            "XcodeList": try keys(XcodeList(xcodes: [])),
            "XcodeInstall": try keys(XcodeWireTests.install),
        ]
    }
}
