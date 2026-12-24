import Foundation
@testable import PercolatorProtocol

/// Version 230's message field pins (#1517): 229's plus the entitlement that turned a simulator service on.
extension WireSurfaceTests {
    static let messageFieldSurfaces230: [String: [String]] = messageFieldSurfaces229.merging([
        "SimulatorServicesState.Service": [
            "effect", "entitlement", "global", "id", "memoryMB", "name", "notInRuntime", "running", "shared", "source",
        ],
        "SimulatorServicesState.Entitlement": ["file", "key"],
        "SimulatorServicesState.Source": ["builtIn", "entitlement", "global", "local", "shared"],
    ]) { $1 }

    /// The keys of 230's new and changed types, every new field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields230() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let entitlement = SimulatorServicesState.Entitlement(key: "k", file: "f")
        let service = SimulatorServicesState.Service(
            id: "g", name: "G", effect: "e", memoryMB: 1, running: true, source: .entitlement, notInRuntime: ["l"], global: true,
            shared: true, entitlement: entitlement)
        return try [
            "SimulatorServicesState.Service": keys(service), "SimulatorServicesState.Entitlement": keys(entitlement),
            "SimulatorServicesState.Source": SimulatorServicesState.Source.allCases.map(\.rawValue).sorted(),
        ]
    }
}
