import Foundation
import PercolatorProtocol

/// The notification for a simulator that keeps the Mac busy (#1573, `simulator.highCPU`). Pure; `locale` only for tests.
public enum SimulatorHighCPUPresentation {
    private static let prefix = "sim-cpu|"

    /// `sim-cpu|<udid>`.
    public static func identifier(udid: String) -> String { prefix + udid }

    /// The simulator a delivered notification is about; nil for any other notification.
    public static func udid(ofIdentifier identifier: String) -> String? {
        identifier.hasPrefix(prefix) ? String(identifier.dropFirst(prefix.count)) : nil
    }

    /// `session`: the owner's name, when known (else its checkout is named). The daemon sends one report per episode;
    /// nothing here deduplicates.
    public static func notice(for report: SimulatorHighCPU, session: String?, locale: Locale = .current) -> HelperNotice {
        let simulator = report.simulator
        let checkout = simulator.outside ? nil : simulator.checkout
        let fullName = simulator.name.isEmpty ? simulator.deviceType ?? simulator.udid : simulator.name
        let name = SlotSimulatorPresentation.shortName(fullName, checkout: checkout)
        let used = min(report.cores, max(1, Int(((simulator.cpuPercent ?? 0) / 100).rounded())))
        let usage = String(
            localized: "This simulator is using about \(used) of your Mac's \(report.cores) CPU cores and has been busy for minutes.",
            bundle: #bundle, locale: locale)
        // One in use here (`reason`) says nothing: Percolator can boot and stream a device it doesn't own.
        let owner: String? = if simulator.outside {
            simulator.reason == .outside ? String(localized: "It isn't one of Percolator's simulators.", bundle: #bundle, locale: locale) : nil
        } else {
            (session ?? checkout).map { String(localized: "It belongs to \($0).", bundle: #bundle, locale: locale) }
        }
        let action = String(localized: "Click to see it in the build queue, where you can shut it down.", bundle: #bundle, locale: locale)
        return HelperNotice(
            identifier: identifier(udid: simulator.udid),
            title: String(localized: "High CPU: \(name)", bundle: #bundle, locale: locale),
            body: [usage, owner, action].compactMap(\.self).joined(separator: " "))
    }

    /// The udids in an episode now.
    public static func busy(_ simulators: [BootedSimulator]?) -> Set<String> {
        Set((simulators ?? []).filter { $0.highCPUSince != nil }.map(\.udid))
    }

    /// The notices to take back: simulators busy before and not now (calm again, or shut down).
    public static func retracted(from old: Set<String>, to new: Set<String>) -> [String] {
        old.subtracting(new).sorted().map { identifier(udid: $0) }
    }
}
