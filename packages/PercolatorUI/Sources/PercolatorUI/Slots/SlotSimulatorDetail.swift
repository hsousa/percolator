import Foundation
import PercolatorProtocol

/// A booted simulator's detail as people read it (#1308): the Mac's popover and the iOS page. Pure.
public struct SlotSimulatorDetail: Equatable, Sendable {
    /// The device type ("iPad Pro 13-inch"), else the device's name.
    public let title: String
    /// `<runtime> · <name>`; the udid when the title already says the name.
    public let subtitle: String
    public let chip: SlotSimulatorChip?
    /// Only while the pin is why it is up.
    public let keptBy: String?
    /// `<project> · <session>`; nil without a known owner session (an outside one never has one).
    public let session: String?
    public let sessionName: String?
    /// `41 min ago · last used 6 min ago`.
    public let booted: String?
    /// The iOS row's: without the last use.
    public let bootedShort: String?
    public let next: String
    public let nextShort: String
    /// The placeholder's SF symbol when there is no picture.
    public let symbol: String

    public var showsOpenInSession: Bool { session != nil }

    /// `keptBySession`: the name of the session whose pin it is, when known. `time` formats a clock time.
    public init(
        _ simulator: BootedSimulator, owner: SlotSimulatorOwner?, keptBySession: String?, now: Date,
        time: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }
    ) {
        let name = simulator.name.isEmpty ? simulator.udid : simulator.name
        let title = simulator.deviceType ?? name
        self.title = title
        subtitle = [simulator.runtime, name == title ? simulator.udid : name].compactMap(\.self).joined(separator: " · ")
        chip = SlotSimulatorChip(simulator, now: now)
        keptBy = simulator.reason == .kept ? Self.keptBy(simulator, session: keptBySession, time: time) : nil
        let owner = simulator.outside ? nil : owner
        session = owner.map { "\($0.project) · \($0.session)" }
        sessionName = owner?.session
        bootedShort = simulator.bootedAt.map { Self.ago($0, now: now) }
        let used = simulator.lastUsedAt.map { String(localized: "last used \(Self.ago($0, now: now))", bundle: #bundle) }
        let line = [bootedShort, used].compactMap(\.self).joined(separator: " · ")
        booted = line.isEmpty ? nil : line
        if let at = simulator.nextShutdownAt.map(time) {
            next = switch simulator.nextShutdownOverCap {
            case true?: String(localized: "Shut down at \(at) unless used (over cap)", bundle: #bundle)
            case false?: String(localized: "Shut down at \(at) unless used (idle)", bundle: #bundle)
            case nil: String(localized: "Shut down at \(at) unless used", bundle: #bundle)
            }
            nextShort = String(localized: "shuts down at \(at)", bundle: #bundle)
        } else {
            next = String(localized: "Stays booted while in use", bundle: #bundle)
            nextShort = String(localized: "stays booted while in use", bundle: #bundle)
        }
        symbol = Self.symbol(simulator.deviceType ?? name)
    }

    /// `com.example.game (foreground)`.
    public static func foreground(_ bundleID: String) -> String {
        String(localized: "\(bundleID) (foreground)", bundle: #bundle)
    }

    /// `12 s ago`, the picture's caption.
    public static func pictureAge(_ takenAt: Date, now: Date) -> String {
        String(localized: "\(Int(max(0, now.timeIntervalSince(takenAt)))) s ago", bundle: #bundle)
    }

    static func ago(_ date: Date, now: Date) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        return minutes < 1 ? String(localized: "<1 min ago", bundle: #bundle) : String(localized: "\(minutes) min ago", bundle: #bundle)
    }

    private static func keptBy(_ simulator: BootedSimulator, session: String?, time: (Date) -> String) -> String {
        guard simulator.keptBySessionID != nil else { return String(localized: "Kept by you", bundle: #bundle) }
        let name = session ?? String(localized: "a session", bundle: #bundle)
        let owner = name.hasSuffix("s") ? "\(name)'" : "\(name)'s"
        guard let at = simulator.keptAt.map(time) else { return String(localized: "Kept by \(owner) handoff", bundle: #bundle) }
        return String(localized: "Kept by \(owner) handoff at \(at)", bundle: #bundle)
    }

    private static func symbol(_ type: String) -> String {
        if type.contains("iPad") { return "ipad" }
        if type.contains("Watch") { return "applewatch" }
        if type.contains("TV") { return "appletv" }
        if type.contains("Vision") { return "visionpro" }
        return "iphone"
    }
}
