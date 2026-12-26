import Foundation
@testable import PercolatorProtocol

/// Version 244's message field pins (#1615): 243's plus a build's link to the second run of its failed tests.
extension WireSurfaceTests {
    static let messageFieldSurfaces244: [String: [String]] = messageFieldSurfaces243.merging([
        "LandingSummary.Build": ["id", "label", "position", "rerun", "rerunOf", "seconds", "startedAt", "state", "step"],
    ]) { $1 }
}
