import Foundation
import PercolatorClient
import PercolatorProtocol

/// The booted simulators of the build queue (ADR 0044, #1307) as people read them. Pure.
public enum SlotSimulatorList {
    /// In use first (live, test, agent, held), then kept, idle (most recently used first: the next to be shut down is
    /// last) and outside. A reason this build doesn't know sorts with the ones in use.
    public static func ordered(_ simulators: [BootedSimulator]) -> [BootedSimulator] {
        func rank(_ reason: BootedSimulatorReason) -> Int {
            switch reason {
            case .live: 0
            case .test: 1
            case .agent: 2
            case .held: 3
            case .unknown: 4
            case .kept: 5
            case .idle: 6
            case .outside: 7
            }
        }
        return simulators.sorted { a, b in
            if rank(a.reason) != rank(b.reason) { return rank(a.reason) < rank(b.reason) }
            if a.reason == .idle, a.lastUsedAt != b.lastUsedAt {
                return (a.lastUsedAt ?? .distantPast) > (b.lastUsedAt ?? .distantPast)
            }
            return a.name == b.name ? a.udid < b.udid : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// `6 sims`, `1 sim`.
    public static func countText(_ count: Int) -> String {
        count == 1 ? String(localized: "1 sim", bundle: #bundle) : String(localized: "\(count) sims", bundle: #bundle)
    }

    /// The iOS section's header: `Simulators · 6 of 4`, without a cap `Simulators · 6`.
    public static func sectionTitle(count: Int, cap: Int?) -> String {
        guard let cap else { return String(localized: "Simulators · \(count)", bundle: #bundle) }
        return String(localized: "Simulators · \(count) of \(cap)", bundle: #bundle)
    }

    /// The iOS section's footer; nil without a cap.
    public static func footer(cap: Int?) -> String? {
        cap.map {
            $0 == 1
                ? String(localized: "Idle ones shut down first when more than 1 is booted.", bundle: #bundle)
                : String(localized: "Idle ones shut down first when more than \($0) are booted.", bundle: #bundle)
        }
    }
}

/// The meter under the pool meters: `6/4 · 14.1 GB`, without a cap `6 · 14.1 GB`. Pure.
public struct SlotSimulatorMeter: Equatable, Sendable {
    public let text: String
    /// The part of the bar within the cap, 0...1.
    public let within: Double
    /// The part past it (drawn after `within`).
    public let over: Double
    public let accessibilityLabel: String

    public var isOverCap: Bool { over > 0 }

    /// `total` = the memory of all of them when the rows' figures are rounded (`SlotQueue.simulatorFootprint`).
    public init(simulators: [BootedSimulator], cap: Int?, total: UInt64? = nil) {
        let count = simulators.count
        let bytes = total ?? simulators.reduce(UInt64(0)) { $0 &+ ($1.footprintBytes ?? 0) }
        let memory = SlotSampleSummary.bytes(bytes)
        let number = cap.map { "\(count)/\($0)" } ?? "\(count)"
        text = "\(number) · \(memory)"
        if let cap, cap > 0 {
            within = Double(min(count, cap)) / Double(max(count, cap))
            over = Double(max(0, count - cap)) / Double(max(count, cap))
        } else {
            within = 0
            over = 0
        }
        let spoken = cap.map { String(localized: "\(count) booted of \($0)", bundle: #bundle) }
            ?? String(localized: "\(count) booted", bundle: #bundle)
        accessibilityLabel = [String(localized: "Simulators", bundle: #bundle), spoken, memory].joined(separator: ", ")
    }
}

/// Why a simulator is up, as its row's chip. Pure.
public struct SlotSimulatorChip: Equatable, Sendable {
    public enum Tint: Equatable, Sendable { case green, blue, purple, gray, orange, red }

    public let text: String
    public let tint: Tint

    /// Nil for a reason this build doesn't know. `Kept` counts the minutes left (rounded up), `Idle` those since the last
    /// use.
    public init?(_ simulator: BootedSimulator, now: Date) {
        switch simulator.reason {
        case .live: (text, tint) = (String(localized: "Live", bundle: #bundle), .green)
        case .test: (text, tint) = (String(localized: "Test", bundle: #bundle), .blue)
        case .agent: (text, tint) = (String(localized: "Agent", bundle: #bundle), .green)
        case .held: (text, tint) = (String(localized: "Held", bundle: #bundle), .blue)
        case .kept:
            tint = .purple
            if let until = simulator.keptUntil {
                let minutes = max(1, Int((until.timeIntervalSince(now) / 60).rounded(.up)))
                text = String(localized: "Kept \(minutes) min", bundle: #bundle)
            } else {
                text = String(localized: "Kept", bundle: #bundle)
            }
        case .idle:
            tint = .gray
            if let used = simulator.lastUsedAt {
                let minutes = Int(max(0, now.timeIntervalSince(used)) / 60)
                text = minutes < 1
                    ? String(localized: "Idle <1 min", bundle: #bundle) : String(localized: "Idle \(minutes) min", bundle: #bundle)
            } else {
                text = String(localized: "Idle", bundle: #bundle)
            }
        case .outside: (text, tint) = (String(localized: "Outside", bundle: #bundle), .orange)
        case .unknown: return nil
        }
    }

    private init(text: String, tint: Tint) {
        self.text = text
        self.tint = tint
    }

    /// Beside the reason while the simulator keeps the host busy (#1573); nil otherwise.
    public static func highCPU(_ simulator: BootedSimulator) -> SlotSimulatorChip? {
        guard simulator.highCPUSince != nil else { return nil }
        return SlotSimulatorChip(text: String(localized: "High CPU", bundle: #bundle), tint: .red)
    }
}

/// The session a simulator belongs to, when this client knows it.
public struct SlotSimulatorOwner: Equatable, Sendable {
    public var project: String
    public var session: String
    public var tile: SlotProjectTile

    public init(project: String, session: String, tile: SlotProjectTile) {
        self.project = project
        self.session = session
        self.tile = tile
    }

    /// `device`'s owner in `store`; nil for an outside one, or a session this client doesn't know.
    @MainActor public static func resolve(
        _ device: BootedSimulator, store: DaemonStore, imageData: (ProjectID, String) -> Data? = { _, _ in nil }
    ) -> SlotSimulatorOwner? {
        resolve(device, session: device.sessionID.flatMap { store.session($0) }, projects: store.projects, imageData: imageData)
    }

    /// `session` = the device's, when known.
    static func resolve(
        _ device: BootedSimulator, session: Session?, projects: [Project], imageData: (ProjectID, String) -> Data? = { _, _ in nil }
    ) -> SlotSimulatorOwner? {
        guard !device.outside, let session, let project = projects.first(where: { $0.id == session.projectID }) else { return nil }
        let icon = ProjectIcon(resolved: project.settings?.effectiveIcon)
        var image: ProjectTileImage?
        if case .image(let token) = icon, let data = imageData(project.id, token) {
            image = ProjectTileImage(project: project.id, data: data)
        }
        return SlotSimulatorOwner(
            project: project.name, session: session.name,
            tile: SlotProjectTile(project: project.id, name: project.name, icon: icon, tint: ProjectTint.shown(project.settings), image: image))
    }
}

/// One simulator's row. Pure.
public struct SlotSimulatorPresentation: Equatable, Sendable, Identifiable {
    public let id: String
    /// The device without xcslot's `ptr-<project>-<checkout>-` prefix when Percolator owns it.
    public let name: String
    /// The owning project, shown beside the name; nil without a known owner and for an outside device.
    public let project: String?
    /// The session; without an owner the checkout's name; outside: "outside Percolator".
    public let subtitle: String
    /// The iOS row's: the subtitle and the memory.
    public let compactSubtitle: String
    public let chip: SlotSimulatorChip?
    /// `High CPU` while it keeps the host busy.
    public let warning: SlotSimulatorChip?
    /// `2.4 GB`; nil before the first sample.
    public let memory: String?
    /// Name, owner, reason, high CPU, memory.
    public let accessibilityLabel: String
    /// The row's leading glyph: the device kind (`SlotSimulatorDevice.symbol`).
    public let symbol: String

    public init(_ simulator: BootedSimulator, owner: SlotSimulatorOwner?, now: Date) {
        id = simulator.udid
        symbol = SlotSimulatorDevice.symbol(simulator)
        let fullName = simulator.name.isEmpty ? simulator.deviceType ?? simulator.udid : simulator.name
        name = Self.shortName(fullName, checkout: simulator.outside ? nil : simulator.checkout)
        let outside = String(localized: "outside Percolator", bundle: #bundle)
        let fallback = simulator.outside ? outside : simulator.checkout ?? simulator.deviceType ?? ""
        let owner = simulator.outside ? nil : owner
        project = owner?.project
        subtitle = owner?.session ?? fallback
        let spokenSubtitle = owner.map { "\($0.project) · \($0.session)" } ?? fallback
        memory = simulator.footprintBytes.map(SlotSampleSummary.bytes)
        compactSubtitle = [subtitle, memory].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
        chip = SlotSimulatorChip(simulator, now: now)
        warning = SlotSimulatorChip.highCPU(simulator)
        accessibilityLabel = [fullName, spokenSubtitle, chip?.text, warning?.text, memory].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

extension SlotSimulatorPresentation {
    /// xcslot names a device `ptr-<project>-<checkout>-<device>`; the owner line already says project and checkout, so a
    /// device of Percolator's shows `<device>`. Whole when the name doesn't carry the checkout or nothing follows it.
    static func shortName(_ name: String, checkout: String?) -> String {
        guard name.hasPrefix("ptr-"), let checkout, !checkout.isEmpty, let range = name.range(of: "-\(checkout)-") else { return name }
        let device = name[range.upperBound...]
        return device.isEmpty ? name : String(device)
    }
}

/// The ONE device-kind → SF Symbol rule for a booted simulator (queue row glyph, detail placeholder). The runtime
/// decides first ("watchOS 12.0"), then the device type's name, then the device's; an unknown kind reads as an iPhone.
/// A new kind of device (an Android emulator) adds its case here. Pure.
public enum SlotSimulatorDevice {
    public static func symbol(_ simulator: BootedSimulator) -> String {
        let runtime = simulator.runtime ?? ""
        let type = simulator.deviceType ?? simulator.name
        if runtime.hasPrefix("watchOS") || type.contains("Watch") { return "applewatch" }
        if runtime.hasPrefix("tvOS") || type.contains("TV") { return "appletv" }
        if runtime.hasPrefix("visionOS") || runtime.hasPrefix("xrOS") || type.contains("Vision") { return "visionpro" }
        if type.contains("iPad") { return "ipad" }
        return "iphone"
    }
}

/// What Shut Down asks before it runs: nothing for an idle simulator of Percolator's, else this. Pure.
public struct SlotSimulatorShutdownPrompt: Equatable, Sendable {
    public let title: String
    public let message: String?

    /// Nil: shut it down at once. `usedBy` names the owner session (else the checkout is named).
    public init?(_ simulator: BootedSimulator, usedBy: String?) {
        guard simulator.outside || simulator.reason != .idle else { return nil }
        let name = simulator.name.isEmpty ? simulator.deviceType ?? simulator.udid : simulator.name
        if simulator.outside {
            title = String(localized: "Shut down \(name)?", bundle: #bundle)
            message = String(localized: "Percolator didn't start it; Xcode or Simulator may be using it.", bundle: #bundle)
        } else {
            if let user = usedBy ?? simulator.checkout {
                title = String(localized: "\(name) is in use by \(user). Shut it down anyway?", bundle: #bundle)
            } else {
                title = String(localized: "\(name) is in use. Shut it down anyway?", bundle: #bundle)
            }
            message = nil
        }
    }
}

/// Which simulator requests a host's daemon knows (`ProtocolFeature`): the UI hides the others.
public struct SlotSimulatorSupport: Equatable, Sendable {
    public var shutDown: Bool
    public var keep: Bool

    public init(shutDown: Bool = true, keep: Bool = true) {
        self.shutDown = shutDown
        self.keep = keep
    }

    /// nil (not connected): neither.
    public init(peerVersion: Int?) {
        shutDown = peerVersion.map { ProtocolFeature.isSupported(method: "slots.simulatorShutdown", byPeer: $0) } ?? false
        keep = peerVersion.map { ProtocolFeature.isSupported(method: "slots.simulatorKeep", byPeer: $0) } ?? false
    }
}
