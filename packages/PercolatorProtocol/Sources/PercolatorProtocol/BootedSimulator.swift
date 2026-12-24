import Foundation

// The booted simulators of a host, carried by `SlotSnapshot.simulators` (ADR 0044). Added in 180 (#1304).

/// Why a booted simulator is up, most telling first. An unknown raw value decodes as `.unknown`.
public enum BootedSimulatorReason: String, Codable, Hashable, Sendable, CaseIterable {
    /// A client streams it.
    case live
    /// An xcslot run holds its device lease.
    case test
    /// An agent's tool connection holds it.
    case agent
    /// Held some other way (an attach under way, another daemon's use, a lease that can't be probed).
    case held
    /// Pinned (`keptUntil`) and nothing stronger: an automatic pin or `simulator.keep` (182, #1306).
    case kept
    /// Owned and unused.
    case idle
    /// Not made by xcslot and unused.
    case outside
    case unknown

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BootedSimulatorReason(rawValue: raw) ?? .unknown
    }
}

/// One booted simulator. Only `udid` is required; a wrong-typed optional field is nil.
public struct BootedSimulator: Codable, Hashable, Sendable, Identifiable {
    public var udid: String
    /// `simctl`'s device name.
    public var name: String
    /// The device type's name ("iPhone 17 Pro").
    public var deviceType: String?
    /// "iOS 27.0".
    public var runtime: String?
    /// The owning session; nil for an outside one or when no unarchived session has its checkout.
    public var sessionID: SessionID?
    /// The owning checkout's directory name, for display.
    public var checkout: String?
    /// Not registered by xcslot with a name. Missing reads true: nothing is taken for owned by default.
    public var outside: Bool
    public var reason: BootedSimulatorReason
    public var bootedAt: Date?
    public var lastUsedAt: Date?
    public var keptUntil: Date?
    public var keptBySessionID: SessionID?
    public var nextShutdownAt: Date?
    /// When the pin ending at `keptUntil` was placed (183, #1308).
    public var keptAt: Date?
    /// True: `nextShutdownAt` is the over-cap eviction's, false: the idle shutdown's; nil without one (183, #1308).
    public var nextShutdownOverCap: Bool?
    /// The latest sample of its process tree.
    public var footprintBytes: UInt64?
    public var processes: Int?
    /// Percent of one core (400 = four cores busy).
    public var cpuPercent: Double?
    /// Since when it has kept at least half the host's cores busy, once that lasted minutes; nil otherwise (229, #1573).
    public var highCPUSince: Date?

    public var id: String { udid }

    public init(
        udid: String, name: String, deviceType: String? = nil, runtime: String? = nil, sessionID: SessionID? = nil,
        checkout: String? = nil, outside: Bool, reason: BootedSimulatorReason, bootedAt: Date? = nil, lastUsedAt: Date? = nil,
        keptUntil: Date? = nil, keptBySessionID: SessionID? = nil, nextShutdownAt: Date? = nil,
        footprintBytes: UInt64? = nil, processes: Int? = nil, cpuPercent: Double? = nil, keptAt: Date? = nil,
        nextShutdownOverCap: Bool? = nil, highCPUSince: Date? = nil
    ) {
        self.udid = udid
        self.name = name
        self.deviceType = deviceType
        self.runtime = runtime
        self.sessionID = sessionID
        self.checkout = checkout
        self.outside = outside
        self.reason = reason
        self.bootedAt = bootedAt
        self.lastUsedAt = lastUsedAt
        self.keptUntil = keptUntil
        self.keptBySessionID = keptBySessionID
        self.nextShutdownAt = nextShutdownAt
        self.footprintBytes = footprintBytes
        self.processes = processes
        self.cpuPercent = cpuPercent
        self.keptAt = keptAt
        self.nextShutdownOverCap = nextShutdownOverCap
        self.highCPUSince = highCPUSince
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        udid = try c.decode(String.self, forKey: .udid)
        func optional<T: Decodable>(_ key: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil }
        name = optional(.name) ?? ""
        deviceType = optional(.deviceType)
        runtime = optional(.runtime)
        sessionID = optional(.sessionID)
        checkout = optional(.checkout)
        outside = optional(.outside) ?? true
        reason = optional(.reason) ?? .unknown
        bootedAt = optional(.bootedAt)
        lastUsedAt = optional(.lastUsedAt)
        keptUntil = optional(.keptUntil)
        keptBySessionID = optional(.keptBySessionID)
        nextShutdownAt = optional(.nextShutdownAt)
        footprintBytes = optional(.footprintBytes)
        processes = optional(.processes)
        cpuPercent = optional(.cpuPercent)
        keptAt = optional(.keptAt)
        nextShutdownOverCap = optional(.nextShutdownOverCap)
        highCPUSince = optional(.highCPUSince)
    }
}

/// `simulator.highCPU` event (229, #1573): a booted simulator, Percolator's or not, has kept at least half the host's cores
/// busy for minutes. Sent once per episode; clients notify from it (no `NotificationKind`: `HostNotification` needs a
/// session).
public struct SimulatorHighCPU: Codable, Hashable, Sendable {
    /// As the build queue lists it, `cpuPercent` and `highCPUSince` set.
    public var simulator: BootedSimulator
    /// The host's core count.
    public var cores: Int

    public init(simulator: BootedSimulator, cores: Int) {
        self.simulator = simulator
        self.cores = cores
    }
}

/// `slots.simulatorSamples|simulatorShutdown|simulatorScreenshot`: names a device, not a session (the build queue is
/// host-level).
public struct SlotSimulatorParams: Codable, Hashable, Sendable {
    public var udid: String

    public init(udid: String) { self.udid = udid }
}

/// `slots.simulatorScreenshot`'s answer (183, #1308): a still of the screen, taken without attaching or holding the device.
public struct SlotSimulatorScreenshot: Codable, Hashable, Sendable {
    public static let maxLongEdge = 640
    public static let maxBytes = 256 * 1024

    public var jpeg: Data
    /// The app in front; nil when it can't be told.
    public var foregroundBundleID: String?

    public init(jpeg: Data, foregroundBundleID: String? = nil) {
        self.jpeg = jpeg
        self.foregroundBundleID = foregroundBundleID
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jpeg = try c.decode(Data.self, forKey: .jpeg)
        foregroundBundleID = (try? c.decodeIfPresent(String.self, forKey: .foregroundBundleID)) ?? nil
    }
}
