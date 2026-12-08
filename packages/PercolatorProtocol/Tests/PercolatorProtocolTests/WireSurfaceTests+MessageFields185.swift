import Foundation
@testable import PercolatorProtocol

/// Version 185's message field pins (#1322): 184's plus `simulator.services`' types and `SimulatorDevice.servicesOff`.
extension WireSurfaceTests {
    static let messageFieldSurfaces185: [String: [String]] = messageFieldSurfaces184.merging([
        "SimulatorDevice": ["isAvailable", "name", "ownedBySession", "runtime", "servicesOff", "state", "udid"],
        "SimulatorServicesParams": ["sessionID", "set", "unset"],
        "SimulatorServicesState": ["changed", "devices", "services", "suggestions", "written"],
        "SimulatorServicesState.Service": ["effect", "id", "memoryMB", "name", "notInRuntime", "running", "source"],
        "SimulatorServicesState.Suggestion": ["entitlement", "file", "id"],
        "SimulatorServicesState.Device": ["booted", "name", "rebootPending", "udid"],
    ]) { _, added in added }

    /// The keys of 185's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields185() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let service = SimulatorServicesState.Service(
            id: "g", name: "G", effect: "e", memoryMB: 1, running: true, source: .shared, notInRuntime: ["l"])
        let suggestion = SimulatorServicesState.Suggestion(id: "g", entitlement: "e", file: "f")
        let device = SimulatorServicesState.Device(udid: "U", name: "n", booted: true, rebootPending: false)
        return try [
            "SimulatorDevice": keys(SimulatorDevice(
                udid: "U", name: "n", runtime: "r", state: .booted, isAvailable: true, ownedBySession: true, servicesOff: ["g"])),
            "SimulatorServicesParams": keys(SimulatorServicesParams(sessionID: session, set: ["g": true], unset: ["h"])),
            "SimulatorServicesState": keys(SimulatorServicesState(
                services: [service], suggestions: [suggestion], devices: [device], changed: ["g"], written: "f")),
            "SimulatorServicesState.Service": keys(service),
            "SimulatorServicesState.Suggestion": keys(suggestion),
            "SimulatorServicesState.Device": keys(device),
        ]
    }
}
