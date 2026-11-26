import PercolatorProtocol

extension SimulatorService {
    /// `simulator.ensure`: `checkout`'s private simulator of device type `type`, found or created (`SimulatorOwnership`).
    func ensure(type: String?, checkout: SimulatorOwnership.Checkout, ownership: SimulatorOwnership) async throws -> SimulatorDevice {
        let udid = try await ownership.ensure(type: type, checkout: checkout, simctl: simctl)
        await changed()
        guard var device = try await list().first(where: { $0.udid == udid }) else {
            throw ProtocolError(code: .simulatorUnavailable, message: "simctl doesn't list the simulator \(udid)")
        }
        if await ownership.udids(of: checkout.worktree).contains(udid) { device.ownedBySession = true }
        return device
    }
}
