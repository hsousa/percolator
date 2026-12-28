import Foundation

/// A simulator tab of a session: `Surface.simulator(id)` shows it. Added in 67 (#290).
public struct SimulatorTab: Codable, Hashable, Sendable, Identifiable {
    public var id: SimulatorTabID
    /// The device the tab shows; nil = no device chosen yet.
    public var udid: String?
    /// The agent that opened the tab; nil: the person did. Added in 252 (#1648), as the next two.
    public var openedBy: AgentID?
    /// The agent the person picked for the tab's notes; nil = the default (`NotedTab.noteRecipient`).
    public var notesAgent: AgentID?
    /// How many unsent notes the tab holds; nil = none.
    public var noteCount: Int?

    public init(id: SimulatorTabID, udid: String? = nil, openedBy: AgentID? = nil, notesAgent: AgentID? = nil, noteCount: Int? = nil) {
        self.id = id
        self.udid = udid
        self.openedBy = openedBy
        self.notesAgent = notesAgent
        self.noteCount = noteCount
    }

    private enum CodingKeys: String, CodingKey { case id, udid, openedBy, notesAgent, noteCount }

    /// A malformed note field reads as nil (never fails the tab).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(SimulatorTabID.self, forKey: .id)
        udid = try container.decodeIfPresent(String.self, forKey: .udid)
        openedBy = (try? container.decodeIfPresent(AgentID.self, forKey: .openedBy)) ?? nil
        notesAgent = (try? container.decodeIfPresent(AgentID.self, forKey: .notesAgent)) ?? nil
        noteCount = ((try? container.decodeIfPresent(Int.self, forKey: .noteCount)) ?? nil).flatMap { $0 > 0 ? $0 : nil }
    }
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

/// A hardware button `simulator.button` presses. Strict: an unknown value fails the request decode (a client sends only
/// what `SimulatorFrame.buttons` or its own toolbar offers). Added in 67 (#290); `volumeUp`/`volumeDown` in 192 (#1371).
public enum SimulatorButton: String, Codable, Hashable, Sendable, CaseIterable {
    case home, lock, volumeUp, volumeDown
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

/// `simulator.fold`'s params: the hinge angle in degrees (0 closed ... 180 open) of a foldable device. Added in 69 (#293).
public struct SimulatorFoldParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    public var angle: Double
    public init(sessionID: SessionID, udid: String, angle: Double) {
        self.sessionID = sessionID; self.udid = udid; self.angle = angle
    }
}

/// Which screen of a device a frame surrounds. Added in 74 (#351).
public enum SimulatorFrameScreen: String, Codable, Hashable, Sendable, CaseIterable { case main, cover, inner }

/// A rectangle in a frame image's point space, top-left origin. Added in 74 (#351).
public struct SimulatorFrameRect: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

/// A screen's four corner radii in points, as seen with the device upright. Added in 184.
public struct SimulatorCornerRadii: Codable, Hashable, Sendable {
    public var topLeft: Double
    public var topRight: Double
    public var bottomLeft: Double
    public var bottomRight: Double
    public init(topLeft: Double, topRight: Double, bottomLeft: Double, bottomRight: Double) {
        self.topLeft = topLeft; self.topRight = topRight; self.bottomLeft = bottomLeft; self.bottomRight = bottomRight
    }
}

/// A 2D device frame (bezel image metadata); the PNG comes from `simulator.frameImage`. Added in 74 (#351).
public struct SimulatorFrame: Codable, Hashable, Sendable, Identifiable {
    /// Content hash; a stale-safe cache key.
    public var id: String
    public var screen: SimulatorFrameScreen
    /// Points; the PNG is 2x.
    public var imageWidth: Double
    public var imageHeight: Double
    /// Points, image space.
    public var screenRect: SimulatorFrameRect
    /// Points; the largest corner when they differ.
    public var screenCornerRadius: Double
    /// Set only when the corners differ (a foldable's cover is tighter on the hinge side); nil = all
    /// `screenCornerRadius`. Malformed reads nil. Added in 184.
    public var screenCornerRadii: SimulatorCornerRadii?
    /// The buttons drawn on the frame that `simulator.button` can press; nil = an older daemon (none clickable). Lossy:
    /// an entry with an unknown button or a bad rect is dropped. Added in 192 (#1371).
    public var buttons: [SimulatorFrameButton]?
    public init(
        id: String, screen: SimulatorFrameScreen, imageWidth: Double, imageHeight: Double, screenRect: SimulatorFrameRect,
        screenCornerRadius: Double, screenCornerRadii: SimulatorCornerRadii? = nil, buttons: [SimulatorFrameButton]? = nil
    ) {
        self.id = id; self.screen = screen; self.imageWidth = imageWidth; self.imageHeight = imageHeight
        self.screenRect = screenRect; self.screenCornerRadius = screenCornerRadius
        self.screenCornerRadii = screenCornerRadii; self.buttons = buttons
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        screen = try values.decode(SimulatorFrameScreen.self, forKey: .screen)
        imageWidth = try values.decode(Double.self, forKey: .imageWidth)
        imageHeight = try values.decode(Double.self, forKey: .imageHeight)
        screenRect = try values.decode(SimulatorFrameRect.self, forKey: .screenRect)
        screenCornerRadius = try values.decode(Double.self, forKey: .screenCornerRadius)
        screenCornerRadii = try? values.decodeIfPresent(SimulatorCornerRadii.self, forKey: .screenCornerRadii)
        buttons = (try? values.decodeIfPresent([LossyFrameButton].self, forKey: .buttons))?.compactMap(\.value)
    }
}

/// A pressable button on a frame: its rect in the frame image's point space (upright, top-left origin). Added in 192 (#1371).
public struct SimulatorFrameButton: Codable, Hashable, Sendable {
    public var button: SimulatorButton
    public var rect: SimulatorFrameRect
    public init(button: SimulatorButton, rect: SimulatorFrameRect) { self.button = button; self.rect = rect }

    /// A finite rect of positive size: anything else is never a hit area.
    var isUsable: Bool {
        [rect.x, rect.y, rect.width, rect.height].allSatisfy(\.isFinite) && rect.width > 0 && rect.height > 0
    }
}

/// One `SimulatorFrame.buttons` entry: nil for an unknown button (a newer daemon's), a malformed or unusable rect.
private struct LossyFrameButton: Decodable {
    let value: SimulatorFrameButton?
    init(from decoder: any Decoder) throws {
        value = (try? SimulatorFrameButton(from: decoder)).flatMap { $0.isUsable ? $0 : nil }
    }
}

/// `simulator.frameImage`'s params. Added in 74 (#351).
public struct SimulatorFrameImageParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    public var frameID: String
    public init(sessionID: SessionID, udid: String, frameID: String) {
        self.sessionID = sessionID; self.udid = udid; self.frameID = frameID
    }
}

/// `simulator.frameImage`'s answer: the frame PNG. Added in 74 (#351).
public struct SimulatorFrameImage: Codable, Hashable, Sendable {
    public var png: Data
    public init(png: Data) { self.png = png }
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

/// Whether a simulator a test run holds plays its sound on the host. Added in 243 (#1612).
public enum SimulatorSound: String, Codable, Hashable, Sendable, CaseIterable {
    /// Muted until the run ends.
    case muted
    /// The person turned it on until the run ends.
    case on
}

/// `simulator.setSound`'s params: `on` false mutes it again. Added in 243 (#1612).
public struct SimulatorSoundParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    public var on: Bool
    public init(sessionID: SessionID, udid: String, on: Bool) {
        self.sessionID = sessionID; self.udid = udid; self.on = on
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
    /// True for a device with two screens (iPhone Duo); nil = not foldable (or an older daemon). Added in 69 (#293).
    public var foldable: Bool?
    /// The hinge angle in degrees (0...180) the daemon last applied or read; nil = unknown / not foldable. Added in 69.
    public var hinge: Double?
    /// 2D device frames (one per screen); nil = none available (or an older daemon). Added in 74 (#351).
    public var frames: [SimulatorFrame]?
    /// The foldable's lit screen (`cover` or `inner`) as the worker last reported it; nil = unknown / not foldable
    /// (the UI then picks by `hinge`). Added in 74 (#351).
    public var litScreen: SimulatorFrameScreen?
    /// Its sound while a test run holds it; nil = nothing mutes it (no run, the setting is off, an older daemon, or a value
    /// this build doesn't know). Added in 243 (#1612).
    public var sound: SimulatorSound?
    public var id: String { udid }

    public init(
        udid: String, status: SimulatorWorkerStatus, capabilities: [String] = [], orientationDegrees: Int = 0,
        settings: SimulatorSettingValues = .init(), axReason: String? = nil, foldable: Bool? = nil, hinge: Double? = nil,
        frames: [SimulatorFrame]? = nil, litScreen: SimulatorFrameScreen? = nil, sound: SimulatorSound? = nil
    ) {
        self.udid = udid; self.status = status; self.capabilities = capabilities
        self.orientationDegrees = orientationDegrees; self.settings = settings; self.axReason = axReason
        self.foldable = foldable; self.hinge = hinge; self.frames = frames; self.litScreen = litScreen
        self.sound = sound
    }

    private enum CodingKeys: String, CodingKey {
        case udid, status, capabilities, orientationDegrees, settings, axReason, foldable, hinge, frames, litScreen, sound
    }

    /// Tolerant: `udid` and `status` are required; the rest default when missing (a malformed `settings` too;
    /// `foldable`, `hinge`, `frames`, `litScreen` and `sound` nil when malformed: one bad frame drops the whole `frames` list).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        udid = try container.decode(String.self, forKey: .udid)
        status = try container.decode(SimulatorWorkerStatus.self, forKey: .status)
        capabilities = try container.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        orientationDegrees = try container.decodeIfPresent(Int.self, forKey: .orientationDegrees) ?? 0
        settings = ((try? container.decodeIfPresent(SimulatorSettingValues.self, forKey: .settings)) ?? nil) ?? .init()
        axReason = try container.decodeIfPresent(String.self, forKey: .axReason)
        foldable = (try? container.decodeIfPresent(Bool.self, forKey: .foldable)) ?? nil
        hinge = (try? container.decodeIfPresent(Double.self, forKey: .hinge)) ?? nil
        frames = (try? container.decodeIfPresent([SimulatorFrame].self, forKey: .frames)) ?? nil
        litScreen = (try? container.decodeIfPresent(SimulatorFrameScreen.self, forKey: .litScreen)) ?? nil
        sound = (try? container.decodeIfPresent(SimulatorSound.self, forKey: .sound)) ?? nil
    }
}

/// `simulator` envelope payload, pushed to connections that sent `simulator.subscribe` for `sessionID`; full replacement.
/// Added in 67 (#290).
public struct SimulatorState: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var devices: [SimulatorDevice]
    /// Attached udids only, sorted by udid.
    public var attached: [SimulatorDeviceState]
    /// Why `devices` may be out of date: the daemon's last device list failed (the last good list is kept). nil = the
    /// list is fine, or an older daemon. Added in 214 (#1477); malformed decodes as nil.
    public var listProblem: String?

    public init(sessionID: SessionID, devices: [SimulatorDevice], attached: [SimulatorDeviceState], listProblem: String? = nil) {
        self.sessionID = sessionID; self.devices = devices; self.attached = attached; self.listProblem = listProblem
    }

    private enum CodingKeys: String, CodingKey { case sessionID, devices, attached, listProblem }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        devices = try container.decode([SimulatorDevice].self, forKey: .devices)
        attached = try container.decode([SimulatorDeviceState].self, forKey: .attached)
        listProblem = (try? container.decodeIfPresent(String.self, forKey: .listProblem)) ?? nil
    }
}

/// One accessibility element of a device's UI tree. Frame is normalised 0–1 in the displayed orientation. Added in 68 (#291).
public struct SimulatorUIElement: Codable, Hashable, Sendable {
    public var role: String
    public var label: String?
    public var value: String?
    /// The app's `accessibilityIdentifier`, nil when it sets none. Added in 190 (#1368); malformed decodes as nil.
    public var identifier: String?
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var enabled: Bool
    public init(role: String, label: String? = nil, value: String? = nil, identifier: String? = nil, x: Double, y: Double,
                w: Double, h: Double, enabled: Bool) {
        self.role = role; self.label = label; self.value = value; self.identifier = identifier
        self.x = x; self.y = y; self.w = w; self.h = h; self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey { case role, label, value, identifier, x, y, w, h, enabled }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try container.decode(String.self, forKey: .role)
        label = try container.decodeIfPresent(String.self, forKey: .label)
        value = try container.decodeIfPresent(String.self, forKey: .value)
        identifier = (try? container.decodeIfPresent(String.self, forKey: .identifier)) ?? nil
        x = try container.decode(Double.self, forKey: .x)
        y = try container.decode(Double.self, forKey: .y)
        w = try container.decode(Double.self, forKey: .w)
        h = try container.decode(Double.self, forKey: .h)
        enabled = try container.decode(Bool.self, forKey: .enabled)
    }
}

/// `simulator.uiTree`'s answer: the screen size in points and its elements. Added in 68 (#291).
public struct SimulatorUITree: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var elements: [SimulatorUIElement]
    /// The name of the app in front; nil: unknown (or an older daemon). Added in 252 (#1648).
    public var app: String?
    public init(width: Int, height: Int, elements: [SimulatorUIElement], app: String? = nil) {
        self.width = width; self.height = height; self.elements = elements; self.app = app
    }
}

/// What `simulator.app` does with its `value`. Strict: an unknown value fails the request decode. Added in 68 (#291).
public enum SimulatorAppAction: String, Codable, Hashable, Sendable, CaseIterable {
    /// `value` = bundle id.
    case launch
    /// `value` = bundle id.
    case terminate
    /// `value` = URL.
    case openURL
}

/// `simulator.app`'s params; answered `.accepted`. Added in 68 (#291).
public struct SimulatorAppParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    public var action: SimulatorAppAction
    public var value: String
    public init(sessionID: SessionID, udid: String, action: SimulatorAppAction, value: String) {
        self.sessionID = sessionID; self.udid = udid; self.action = action; self.value = value
    }
}

/// `simulator.text`'s params: type `text`, then press `keys` (names as the daemon validates them); answered `.accepted`. Added in 68 (#291).
public struct SimulatorTextParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    public var text: String
    public var keys: [String]?
    public init(sessionID: SessionID, udid: String, text: String, keys: [String]? = nil) {
        self.sessionID = sessionID; self.udid = udid; self.text = text; self.keys = keys
    }
}
