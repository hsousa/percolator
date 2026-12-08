import Foundation

// Pins that keep a booted simulator up (ADR 0044, #1306). Added in 182.

/// How long a pin lasts.
public enum SimulatorKeep {
    /// An automatic pin's minutes, and an explicit one's when it names none.
    public static let defaultMinutes = 30
    /// What an explicit pin may ask for; anything else is clamped into it.
    public static let minutes = 1...120

    /// `minutes` clamped to `SimulatorKeep.minutes`; nil = `defaultMinutes`.
    public static func clamped(_ minutes: Int?) -> Int {
        min(max(minutes ?? defaultMinutes, Self.minutes.lowerBound), Self.minutes.upperBound)
    }
}

/// `simulator.keep`: pin `udid`, or with none every booted device the session's checkout owns. Session-scoped like every
/// `simulator.*` request.
public struct SimulatorKeepParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String?
    /// Clamped to `SimulatorKeep.minutes`; nil = `SimulatorKeep.defaultMinutes`.
    public var minutes: Int?

    public init(sessionID: SessionID, udid: String? = nil, minutes: Int? = nil) {
        self.sessionID = sessionID
        self.udid = udid
        self.minutes = minutes
    }
}

/// `slots.simulatorKeep`: the person pins a booted device from the build queue (host-level).
public struct SlotSimulatorKeepParams: Codable, Hashable, Sendable {
    public var udid: String
    /// Clamped to `SimulatorKeep.minutes`; nil = `SimulatorKeep.defaultMinutes`.
    public var minutes: Int?

    public init(udid: String, minutes: Int? = nil) {
        self.udid = udid
        self.minutes = minutes
    }
}

/// `simulator.keep`'s answer: each pinned device and how long it now stays (a pin extends, never shortens).
public struct SimulatorKept: Codable, Hashable, Sendable {
    public struct Device: Codable, Hashable, Sendable {
        public var udid: String
        public var keptUntil: Date

        public init(udid: String, keptUntil: Date) {
            self.udid = udid
            self.keptUntil = keptUntil
        }
    }

    public var devices: [Device]

    public init(devices: [Device]) { self.devices = devices }
}
