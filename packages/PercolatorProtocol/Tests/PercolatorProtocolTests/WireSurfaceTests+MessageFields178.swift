import Foundation
@testable import PercolatorProtocol

/// Version 178's message field pins (#1286): 177's plus `simulator.rotate`'s params and answer.
extension WireSurfaceTests {
    static let messageFieldSurfaces178: [String: [String]] = messageFieldSurfaces177.merging([
        "SimulatorRotateParams": ["direction", "orientation", "sessionID", "udid"],
        "SimulatorRotated": ["displayDegrees", "orientation"],
    ]) { _, added in added }

    /// The keys of 178's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields178() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        return try [
            "SimulatorRotateParams": keys(SimulatorRotateParams(sessionID: session, udid: "U", direction: .left, orientation: .portrait)),
            "SimulatorRotated": keys(SimulatorRotated(orientation: .landscapeLeft, displayDegrees: 270)),
        ]
    }
}
