import Foundation
@testable import PercolatorProtocol

/// Version 214's message field pins (#1477): 213's plus `SimulatorState.listProblem`.
extension WireSurfaceTests {
    static let messageFieldSurfaces214: [String: [String]] = messageFieldSurfaces213.merging([
        "SimulatorState": ["attached", "devices", "listProblem", "sessionID"],
    ]) { _, added in added }

    /// The keys of 214's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields214() throws -> [String: [String]] {
        let state = SimulatorState(sessionID: session.id, devices: [], attached: [simulatorDeviceState], listProblem: "p")
        let keys = (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(state)) as? [String: Any])?.keys.sorted() ?? []
        return ["SimulatorState": keys]
    }
}
