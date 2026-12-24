import Foundation
import os
import PercolatorProtocol
import SlotsClient

/// Applies a changed service set to a booted private simulator (ADR 0045, #1322): xcslot writes `disabled.plist` only while
/// a device is shut down, so a booted one whose set changed is rebooted as soon as nothing uses it: owned and reason
/// `idle` in the booted inventory (no lease, hold, attach, live stream, other daemon's use or pin: never mid-test), through
/// `OwnedSimulatorShutdown` (holds re-checked right before), then its file written (`sim services`) and booted again.
/// One reboot at a time, never awaited by a look. A device that went down meanwhile needs nothing: its next boot applies
/// (`SimulatorServicesSync.prepareBoot`, or xcslot's own).
actor SimulatorServicesReboot {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    private let shutdown: OwnedSimulatorShutdown
    private let registry: any SimulatorRegistry
    private let boot: @Sendable (String) async throws -> Void
    /// Uppercased udids waiting for a reboot.
    private var pending: Set<String> = []
    /// Uppercased udids not to reboot for now (abandoned, being shut down, #1330): how many callers hold each off.
    private var suspended: [String: Int] = [:]
    /// The uppercased udid `pass` reboots.
    private var rebooting: String?
    private var pass: Task<Void, Never>?
    private var stopped = false

    init(shutdown: OwnedSimulatorShutdown, registry: any SimulatorRegistry, boot: @escaping @Sendable (String) async throws -> Void) {
        self.shutdown = shutdown
        self.registry = registry
        self.boot = boot
    }

    /// `udid` booted with another set than its registry entry's now.
    func mark(_ udid: String) { pending.insert(udid.uppercased()) }

    func isPending(_ udid: String) -> Bool { pending.contains(udid.uppercased()) }

    /// No reboot of `udids` starts until as many `resume`s; returns once one already under way is over (booted again,
    /// so the caller's shutdown comes after).
    func suspend(_ udids: Set<String>) async {
        let keys = Set(udids.map { $0.uppercased() })
        for key in keys { suspended[key, default: 0] += 1 }
        while let rebooting, keys.contains(rebooting), let pass { await pass.value }
    }

    func resume(_ udids: Set<String>) {
        for key in Set(udids.map { $0.uppercased() }) {
            suspended[key] = suspended[key].flatMap { $0 > 1 ? $0 - 1 : nil }
        }
    }

    /// The inventory looked: pending devices no longer booted are dropped; the first free one is rebooted (the next look
    /// takes the next).
    func observe(_ list: [BootedSimulator]) {
        guard !pending.isEmpty else { return }
        pending.formIntersection(list.map { $0.udid.uppercased() })
        guard pass == nil, !stopped,
              let device = list.first(where: {
                  let key = $0.udid.uppercased()
                  return pending.contains(key) && suspended[key] == nil && !$0.outside && $0.reason == .idle
              })
        else { return }
        rebooting = device.udid.uppercased()
        pass = Task { await self.reboot(device.udid) }
    }

    /// Returns once no reboot is under way (tests).
    func settled() async {
        while let running = pass { await running.value }
    }

    func stop() async {
        stopped = true
        await pass?.value
    }

    private func reboot(_ udid: String) async {
        defer { (pass, rebooting) = (nil, nil) }
        let key = udid.uppercased()
        switch await shutdown(udid: key, registered: udid, droppingOwnUse: true) {
        case .down: break
        case .inUse, .claimRefused, .refused: return
        }
        pending.remove(key)
        // Shut down now: xcslot writes the stored set into its file.
        if case .failure(let error) = await registry.call(.services(udid: udid, overrides: nil), as: SlotsSimServicesState.self) {
            Self.logger.error("simulator \(udid, privacy: .public): services not written (\(error.message, privacy: .public))")
        }
        do {
            try await boot(udid)
            Self.logger.info("rebooted simulator \(udid, privacy: .public) with its changed services")
        } catch {
            Self.logger.error("simulator \(udid, privacy: .public) shut down for its services but didn't boot again: \(String(describing: error), privacy: .public)")
        }
    }
}
