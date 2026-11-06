import Foundation

/// A simulator tab of a session: `Surface.simulator(id)` shows it. Added in 67 (#290).
public struct SimulatorTab: Codable, Hashable, Sendable, Identifiable {
    public var id: SimulatorTabID
    /// The device the tab shows; nil = no device chosen yet.
    public var udid: String?
    public init(id: SimulatorTabID, udid: String? = nil) { self.id = id; self.udid = udid }
}

/// `simulator.openTab`'s params; answered `.simulatorTab(id)`. Added in 67 (#290).
public struct SimulatorOpenTabParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String?
    public var region: LayoutRegion?
    public init(sessionID: SessionID, udid: String? = nil, region: LayoutRegion? = nil) {
        self.sessionID = sessionID; self.udid = udid; self.region = region
    }
}

/// `simulator.setTabDevice`'s params. Added in 67 (#290).
public struct SimulatorTabDeviceParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: SimulatorTabID
    public var udid: String
    public init(sessionID: SessionID, tabID: SimulatorTabID, udid: String) {
        self.sessionID = sessionID; self.tabID = tabID; self.udid = udid
    }
}

/// A hardware button `simulator.button` presses. Strict: an unknown value fails the request decode. Added in 67 (#290).
public enum SimulatorButton: String, Codable, Hashable, Sendable, CaseIterable {
    case home, lock
}

/// `simulator.button`'s params. Added in 67 (#290).
public struct SimulatorButtonParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    public var button: SimulatorButton
    public init(sessionID: SessionID, udid: String, button: SimulatorButton) {
        self.sessionID = sessionID; self.udid = udid; self.button = button
    }
}

/// An attached device's worker state. Tolerant: an unknown string decodes as `.stopped`. Added in 67 (#290).
public enum SimulatorWorkerStatus: String, Codable, Hashable, Sendable, CaseIterable {
    case running, restarting, fused, stopped

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .stopped
    }
}

/// Read-back values, same strings `simulator.control` takes ("on"/"off", "light"/"dark", a content-size category,
/// a colour filter, "lat,lon"); nil = unknown/unreadable. Added in 67 (#290).
public struct SimulatorSettingValues: Codable, Hashable, Sendable {
    public var appearance: String?
    public var contentSize: String?
    public var increaseContrast: String?
    public var reduceMotion: String?
    public var reduceTransparency: String?
    public var buttonShapes: String?
    public var voiceOver: String?
    public var colorFilter: String?
    public var location: String?

    public init(
        appearance: String? = nil, contentSize: String? = nil, increaseContrast: String? = nil, reduceMotion: String? = nil,
        reduceTransparency: String? = nil, buttonShapes: String? = nil, voiceOver: String? = nil, colorFilter: String? = nil,
        location: String? = nil
    ) {
        self.appearance = appearance; self.contentSize = contentSize; self.increaseContrast = increaseContrast
        self.reduceMotion = reduceMotion; self.reduceTransparency = reduceTransparency; self.buttonShapes = buttonShapes
        self.voiceOver = voiceOver; self.colorFilter = colorFilter; self.location = location
    }

    /// The read-back value for `setting`: `locationSet` reads `location`; `locationClear` and `liquidGlass` have none.
    public subscript(setting: SimulatorSetting) -> String? {
        switch setting {
        case .appearance: appearance
        case .contentSize: contentSize
        case .increaseContrast: increaseContrast
        case .reduceMotion: reduceMotion
        case .reduceTransparency: reduceTransparency
        case .buttonShapes: buttonShapes
        case .voiceOver: voiceOver
        case .colorFilter: colorFilter
        case .locationSet: location
        case .locationClear, .liquidGlass: nil
        }
    }
}

/// One attached device's live state. Added in 67 (#290).
public struct SimulatorDeviceState: Codable, Hashable, Sendable, Identifiable {
    public var udid: String
    public var status: SimulatorWorkerStatus
    /// Sorted.
    public var capabilities: [String]
    /// Clockwise: 0, 90, 180 or 270.
    public var orientationDegrees: Int
    public var settings: SimulatorSettingValues
    /// The worker hello's `reason.axSettings`: why accessibility settings can't be read or changed.
    public var axReason: String?
    public var id: String { udid }

    public init(
        udid: String, status: SimulatorWorkerStatus, capabilities: [String] = [], orientationDegrees: Int = 0,
        settings: SimulatorSettingValues = .init(), axReason: String? = nil
    ) {
        self.udid = udid; self.status = status; self.capabilities = capabilities
        self.orientationDegrees = orientationDegrees; self.settings = settings; self.axReason = axReason
    }

    private enum CodingKeys: String, CodingKey { case udid, status, capabilities, orientationDegrees, settings, axReason }

    /// Tolerant: `udid` and `status` are required; the rest default when missing (a malformed `settings` too).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        udid = try container.decode(String.self, forKey: .udid)
        status = try container.decode(SimulatorWorkerStatus.self, forKey: .status)
        capabilities = try container.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        orientationDegrees = try container.decodeIfPresent(Int.self, forKey: .orientationDegrees) ?? 0
        settings = ((try? container.decodeIfPresent(SimulatorSettingValues.self, forKey: .settings)) ?? nil) ?? .init()
        axReason = try container.decodeIfPresent(String.self, forKey: .axReason)
    }
}

/// `simulator` envelope payload, pushed to connections that sent `simulator.subscribe` for `sessionID`; full replacement.
/// Added in 67 (#290).
public struct SimulatorState: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var devices: [SimulatorDevice]
    /// Attached udids only, sorted by udid.
    public var attached: [SimulatorDeviceState]
    public init(sessionID: SessionID, devices: [SimulatorDevice], attached: [SimulatorDeviceState]) {
        self.sessionID = sessionID; self.devices = devices; self.attached = attached
    }
}
