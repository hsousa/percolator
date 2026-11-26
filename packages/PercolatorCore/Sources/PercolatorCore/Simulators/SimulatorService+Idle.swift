import Foundation

/// What `SimulatorIdleShutdown` needs of the service (#1018).
extension SimulatorService {
    /// The uppercased udids of every booted device, whatever its platform (`list` shows iOS only).
    func bootedUDIDs() async throws -> Set<String> {
        struct Listing: Decodable {
            struct Entry: Decodable { let udid: String; let state: String }
            let devices: [String: [Entry]]
        }
        let listing = try JSONDecoder().decode(Listing.self, from: try await simctl.run(["list", "devices", "-j"]))
        return Set(listing.devices.values.joined().filter { $0.state == "Booted" }.map { $0.udid.uppercased() })
    }
}
