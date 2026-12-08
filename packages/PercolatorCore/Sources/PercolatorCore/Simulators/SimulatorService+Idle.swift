import Foundation
import PercolatorProtocol
import SlotsClient

/// What `SimulatorIdleShutdown`, the eviction and the person's shutdown need of the service (#1018, #1305).
extension SimulatorService {
    /// `slots.simulatorShutdown` (#1305, ADR 0044): the person shuts down any booted device from the build queue (the
    /// client confirmed, so holds don't keep it): `shutdown` (teardown, then `simctl shutdown`), owned or outside alike
    /// (an outside device a tab here streams is detached too). Not booted -> nothing.
    func personShutdown(udid: String) async throws {
        try validator(udid)
        let booted: Set<String>
        do { booted = try await bootedUDIDs() } catch {
            throw ProtocolError(code: .simulatorUnavailable, message: "Couldn't list simulators: \(error)")
        }
        let key = udid.uppercased()
        guard booted.contains(key) else { return }
        try await shutdown(udid: udid)
    }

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

/// THE way the daemon shuts down, on its own, a device it owns (idle shutdown #1018, eviction #1305): under an exclusive
/// use claim (no other daemon of this home uses it), `shutdownIfUnused` (holds re-checked before the teardown and the
/// power-off), powered off by `xcslot sim expire --shutdown` (booted and lease re-checked under the name's lock).
struct OwnedSimulatorShutdown: Sendable {
    enum Outcome: Sendable, Equatable {
        case down
        /// Held or attaching here: nothing done.
        case inUse
        /// The use claim wasn't granted (another daemon uses it, or this daemon holds it): nothing done.
        case claimRefused
        /// xcslot left it running after the teardown (leased again, its name locked, a `simctl` failure).
        case refused
    }

    let service: SimulatorService
    let registry: any SimulatorRegistry
    let uses: SimulatorUses

    /// `registered`: the registry's spelling of `udid`. `droppingOwnUse`: a tab of this daemon showing it doesn't keep it
    /// (`SimulatorUses.claim(udid:droppingOwnUse:)`).
    func callAsFunction(udid: String, registered: String, droppingOwnUse: Bool = false) async -> Outcome {
        // Held until the device is down: no other daemon shuts it down or publishes a use unseen.
        guard let claim = await uses.claim(udid: udid, droppingOwnUse: droppingOwnUse) else {
            uses.endClaim(udid: udid)
            return .claimRefused
        }
        defer {
            claim.release()
            uses.endClaim(udid: udid)
        }
        let registry = registry
        do {
            let down = try await service.shutdownIfUnused(udid: udid) { _ in
                let changes = await registry.changes(.expire(prefix: nil, delete: .none, shutdown: [registered]))
                // In any letter case: `registered` may be `simctl`'s spelling (the eviction's).
                guard changes?.shutDown.contains(where: { $0.uppercased() == registered.uppercased() }) == true else {
                    throw Refused()
                }
            }
            return down ? .down : .inUse
        } catch {
            // Only the power-off throws, and only `Refused`.
            return .refused
        }
    }

    private struct Refused: Error {}
}
