import Foundation

/// Simulator surface wire models (#24). Device ids are CoreSimulator UDIDs; host qualification comes from the
/// `SessionID` every request carries.
public enum SimulatorBootState: String, Codable, Hashable, Sendable, CaseIterable {
    case shutdown = "Shutdown", booting = "Booting", booted = "Booted", shuttingDown = "Shutting Down", unknown

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }
}

public struct SimulatorDevice: Codable, Hashable, Sendable, Identifiable {
    public var udid: String
    public var name: String
    public var runtime: String
    public var state: SimulatorBootState
    public var isAvailable: Bool
    /// True when the device is registered to the checkout of the session that sent `simulator.list` (or `simulator.ensure`);
    /// omitted otherwise. Added in 145 (#1017).
    public var ownedBySession: Bool?
    /// A private (slimmed) simulator's off service ids (`simulator.services`), set on the session's own devices; nil = not
    /// slimmed or not known. Added in 185 (#1322, ADR 0045).
    public var servicesOff: [String]?
    /// The directory name of the checkout a Percolator device was made for (any session's, not only the asker's); nil for
    /// one xcslot doesn't know by name. Added in 188 (#1319).
    public var checkout: String?
    /// The name of the project owning that checkout, when this daemon has a session there; nil otherwise. Added in 188.
    public var project: String?
    /// The name of the unarchived session whose checkout that is, when this daemon has one; nil otherwise. Added in 210.
    public var sessionName: String?
    public var id: String { udid }

    public init(
        udid: String, name: String, runtime: String, state: SimulatorBootState, isAvailable: Bool, ownedBySession: Bool? = nil,
        servicesOff: [String]? = nil, checkout: String? = nil, project: String? = nil, sessionName: String? = nil
    ) {
        self.udid = udid; self.name = name; self.runtime = runtime; self.state = state; self.isAvailable = isAvailable
        self.ownedBySession = ownedBySession
        self.servicesOff = servicesOff
        self.checkout = checkout
        self.project = project
        self.sessionName = sessionName
    }

    private enum CodingKeys: String, CodingKey { case udid, name, runtime, state, isAvailable, ownedBySession, servicesOff, checkout, project, sessionName }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        udid = try container.decode(String.self, forKey: .udid)
        name = try container.decode(String.self, forKey: .name)
        runtime = try container.decode(String.self, forKey: .runtime)
        state = try container.decode(SimulatorBootState.self, forKey: .state)
        isAvailable = try container.decode(Bool.self, forKey: .isAvailable)
        ownedBySession = (try? container.decodeIfPresent(Bool.self, forKey: .ownedBySession)) ?? nil
        servicesOff = (try? container.decodeIfPresent([String].self, forKey: .servicesOff)) ?? nil
        checkout = (try? container.decodeIfPresent(String.self, forKey: .checkout)) ?? nil
        project = (try? container.decodeIfPresent(String.self, forKey: .project)) ?? nil
        sessionName = (try? container.decodeIfPresent(String.self, forKey: .sessionName)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(udid, forKey: .udid)
        try container.encode(name, forKey: .name)
        try container.encode(runtime, forKey: .runtime)
        try container.encode(state, forKey: .state)
        try container.encode(isAvailable, forKey: .isAvailable)
        if ownedBySession == true { try container.encode(true, forKey: .ownedBySession) }
        try container.encodeIfPresent(servicesOff, forKey: .servicesOff)
        try container.encodeIfPresent(checkout, forKey: .checkout)
        try container.encodeIfPresent(project, forKey: .project)
        try container.encodeIfPresent(sessionName, forKey: .sessionName)
    }
}

/// `simulator.ensure`: the session checkout's private simulator of device type `type` (a name; nil = the daemon's default),
/// created when missing. Added in 145 (#1017).
public struct SimulatorEnsureParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var type: String?
    public init(sessionID: SessionID, type: String? = nil) { self.sessionID = sessionID; self.type = type }
}

/// A live setting the controls panel can change. `value` strings: toggles `"on"`/`"off"`; `appearance`
/// `"light"`/`"dark"`; `contentSize` a simctl content-size category; `colorFilter` `"none"|"grayscale"|"protanopia"|
/// "deuteranopia"|"tritanopia"`; `liquidGlass` `"clear"|"tinted"`; `locationSet` `"<lat>,<lon>"`; `locationClear` `""`.
public enum SimulatorSetting: String, Codable, Hashable, Sendable, CaseIterable {
    case appearance, contentSize, increaseContrast
    case reduceMotion, reduceTransparency, buttonShapes, voiceOver, colorFilter, liquidGlass
    case locationSet, locationClear
}

public struct SimulatorDeviceParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    public init(sessionID: SessionID, udid: String) { self.sessionID = sessionID; self.udid = udid }
}

/// A device's physical orientation, UIDeviceOrientation naming: the device turned clockwise from portrait lands in
/// `landscapeRight` (90), then `portraitUpsideDown` (180), `landscapeLeft` (270). Added in 178 (#1286).
public enum SimulatorOrientation: String, Codable, Hashable, Sendable, CaseIterable {
    case portrait, landscapeRight, portraitUpsideDown, landscapeLeft

    /// Clockwise degrees from portrait.
    public var degrees: Int {
        switch self {
        case .portrait: 0
        case .landscapeRight: 90
        case .portraitUpsideDown: 180
        case .landscapeLeft: 270
        }
    }

    /// The orientation `degrees` clockwise from portrait (any multiple of 90, wrapped); nil when not a quarter turn.
    public init?(degrees: Int) {
        guard degrees % 90 == 0 else { return nil }
        let wrapped = ((degrees % 360) + 360) % 360
        guard let match = Self.allCases.first(where: { $0.degrees == wrapped }) else { return nil }
        self = match
    }
}

/// `simulator.rotate`'s turn: `right` = clockwise. Added in 178 (#1286).
public enum SimulatorRotateDirection: String, Codable, Hashable, Sendable, CaseIterable { case left, right }

/// `simulator.rotate`: neither `direction` nor `orientation` = one turn right, answered `.accepted` (as before 178); one
/// of them = that turn, or the turns reaching that orientation, answered `.simulatorRotated`; both = `invalidRequest`.
/// An unknown direction or orientation fails the request. Fields added in 178 (#1286).
public struct SimulatorRotateParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    public var direction: SimulatorRotateDirection?
    public var orientation: SimulatorOrientation?

    public init(sessionID: SessionID, udid: String, direction: SimulatorRotateDirection? = nil, orientation: SimulatorOrientation? = nil) {
        self.sessionID = sessionID; self.udid = udid; self.direction = direction; self.orientation = orientation
    }

    /// Whether the caller asked for the `.simulatorRotated` answer.
    public var namesATurn: Bool { direction != nil || orientation != nil }
}

/// `simulator.rotate`'s answer when it named a turn: the device's orientation after it, and the turn clients show
/// (`displayDegrees`: a foldable's lit-screen picture turn, else the device's). Added in 178 (#1286).
public struct SimulatorRotated: Codable, Hashable, Sendable {
    public var orientation: SimulatorOrientation
    public var displayDegrees: Int

    public init(orientation: SimulatorOrientation, displayDegrees: Int) {
        self.orientation = orientation; self.displayDegrees = displayDegrees
    }
}

public struct SimulatorControlParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    public var setting: SimulatorSetting
    public var value: String
    public init(sessionID: SessionID, udid: String, setting: SimulatorSetting, value: String) {
        self.sessionID = sessionID; self.udid = udid; self.setting = setting; self.value = value
    }
}

public struct SimulatorTouch: Codable, Hashable, Sendable {
    public enum Phase: String, Codable, Hashable, Sendable, CaseIterable { case down, move, up }
    public var phase: Phase
    /// Normalised 0–1 in the displayed orientation.
    public var x: Double
    public var y: Double
    public var pointer: Int
    public init(phase: Phase, x: Double, y: Double, pointer: Int) {
        self.phase = phase; self.x = x; self.y = y; self.pointer = pointer
    }
}

public struct SimulatorInputParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    /// Monotonic per attachment; a batch whose `seq` is not greater than the last applied one is dropped.
    public var seq: UInt64
    public var events: [SimulatorTouch]
    public init(sessionID: SessionID, udid: String, seq: UInt64, events: [SimulatorTouch]) {
        self.sessionID = sessionID; self.udid = udid; self.seq = seq; self.events = events
    }
}

/// One mouse event for an iPad simulator's own pointer (`simulator.pointer`). Added in 223 (#1544).
public struct SimulatorPointerEvent: Codable, Hashable, Sendable {
    /// `begin` gives the device a pointer, `end` removes it; the others need a `begin` first.
    public enum Kind: String, Codable, Hashable, Sendable, CaseIterable { case begin, move, buttons, scroll, end }
    /// Where a finger scroll on a trackpad is; a mouse wheel's step has none.
    public enum ScrollPhase: String, Codable, Hashable, Sendable, CaseIterable { case began, changed, ended }
    /// `buttons` bits.
    public static let primaryButton = 1
    public static let secondaryButton = 2
    /// The daemon refuses a larger `dx` or `dy`, either way.
    public static let maxDelta = 10_000.0

    public var kind: Kind
    /// `move`: where the pointer goes, normalised 0...1 in the displayed orientation.
    public var x: Double?
    public var y: Double?
    /// `scroll`: how far the content moves, in points.
    public var dx: Double?
    public var dy: Double?
    public var phase: ScrollPhase?
    /// `buttons`: every button held from now on.
    public var buttons: Int?

    public init(kind: Kind, x: Double? = nil, y: Double? = nil, dx: Double? = nil, dy: Double? = nil, phase: ScrollPhase? = nil,
                buttons: Int? = nil) {
        self.kind = kind; self.x = x; self.y = y; self.dx = dx; self.dy = dy; self.phase = phase; self.buttons = buttons
    }

    public static let begin = SimulatorPointerEvent(kind: .begin)
    public static let end = SimulatorPointerEvent(kind: .end)
    public static func move(x: Double, y: Double) -> Self { Self(kind: .move, x: x, y: y) }
    public static func scroll(dx: Double, dy: Double, phase: ScrollPhase? = nil) -> Self {
        Self(kind: .scroll, dx: dx, dy: dy, phase: phase)
    }
    public static func buttons(_ held: Int) -> Self { Self(kind: .buttons, buttons: held) }
}

/// No `seq`: a client sends one batch at a time.
public struct SimulatorPointerParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    public var events: [SimulatorPointerEvent]
    public init(sessionID: SessionID, udid: String, events: [SimulatorPointerEvent]) {
        self.sessionID = sessionID; self.udid = udid; self.events = events
    }
}

public struct SimulatorScreenshotParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    /// When set, the daemon also commits the PNG to this agent's attachment store.
    public var attachTo: AgentID?
    /// With `attachTo`: the attachment is the capture at this size (`ImageResizer`), the full capture is committed too
    /// (`SimulatorScreenshot.attachmentSource`). nil = the full capture only (older clients). Added in 82 (#271).
    public var imageSize: ImageSizePreset?
    public init(sessionID: SessionID, udid: String, attachTo: AgentID?, imageSize: ImageSizePreset? = nil) {
        self.sessionID = sessionID; self.udid = udid; self.attachTo = attachTo; self.imageSize = imageSize
    }
}

public struct SimulatorScreenshot: Codable, Hashable, Sendable {
    /// At most `AttachmentLimits.maxReadBytes`: a larger capture comes back as a downscaled PNG copy, while the committed
    /// attachment (`attachmentID`) keeps the full-resolution bytes.
    public var png: Data
    public var attachmentID: AttachmentID?
    /// The committed attachment's info, set with `attachmentID`. Added in 67 (#290).
    public var attachment: AttachmentInfo?
    /// Set only when `png` is a downscaled copy: the full-resolution capture, read with `simulator.screenshot.read`. Added in 77 (#312).
    public var full: SimulatorFullCapture?

    /// Set when the request asked for an `imageSize`: the full capture, committed too (what `attachment.derive` resizes
    /// from; `attachment` itself when the size left the capture as it is). Added in 82 (#271).
    public var attachmentSource: AttachmentInfo?

    public init(
        png: Data, attachmentID: AttachmentID?, attachment: AttachmentInfo? = nil, full: SimulatorFullCapture? = nil,
        attachmentSource: AttachmentInfo? = nil
    ) {
        self.png = png; self.attachmentID = attachmentID; self.attachment = attachment; self.full = full
        self.attachmentSource = attachmentSource
    }

    private enum CodingKeys: String, CodingKey { case png, attachmentID, attachment, full, attachmentSource }

    /// Tolerant: a missing or malformed `attachment`, `full` or `attachmentSource` decodes as nil.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        png = try container.decode(Data.self, forKey: .png)
        attachmentID = try container.decodeIfPresent(AttachmentID.self, forKey: .attachmentID)
        attachment = (try? container.decodeIfPresent(AttachmentInfo.self, forKey: .attachment)) ?? nil
        full = (try? container.decodeIfPresent(SimulatorFullCapture.self, forKey: .full)) ?? nil
        attachmentSource = (try? container.decodeIfPresent(AttachmentInfo.self, forKey: .attachmentSource)) ?? nil
    }
}

/// A full-resolution capture the daemon holds for `simulator.screenshot.read`. Added in 77 (#312).
public struct SimulatorFullCapture: Codable, Hashable, Sendable {
    /// Largest `SimulatorScreenshotReadParams.length`.
    public static let maxChunkBytes = 4 << 20
    /// Largest full capture the daemon keeps (its simctl capture cap); clients refuse a larger `size`.
    public static let maxSize = 64 << 20
    /// Random, daemon-issued.
    public var id: String
    /// Bytes of the full PNG.
    public var size: Int
    /// Daemon-side absolute path; only meaningful on a local host ("" on a remote connection).
    public var path: String
    public init(id: String, size: Int, path: String) {
        self.id = id; self.size = size; self.path = path
    }
}

/// `simulator.screenshot.read`: bytes `offset..<offset+length` of a full capture. Added in 77 (#312).
public struct SimulatorScreenshotReadParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var udid: String
    public var id: String
    public var offset: Int
    public var length: Int
    public init(sessionID: SessionID, udid: String, id: String, offset: Int, length: Int) {
        self.sessionID = sessionID; self.udid = udid; self.id = id; self.offset = offset; self.length = length
    }
}

/// `simulator.screenshot.read`'s answer: `data` is at most `length` bytes, `total` the capture's size. Added in 77 (#312).
public struct SimulatorScreenshotChunk: Codable, Hashable, Sendable {
    public var data: Data
    public var total: Int
    public init(data: Data, total: Int) { self.data = data; self.total = total }
}

/// `simulator.attach`'s answer. Added in 64 (#289).
public struct SimulatorAttached: Codable, Hashable, Sendable {
    public var udid: String
    /// Video lane stream id, `SimulatorWire.streamFlag` set.
    public var streamID: UInt32
    public var width: Int
    public var height: Int
    /// Clockwise: 0, 90, 180 or 270.
    public var orientationDegrees: Int
    /// Local connections only.
    public var ringName: String?
    public init(udid: String, streamID: UInt32, width: Int, height: Int, orientationDegrees: Int, ringName: String?) {
        self.udid = udid; self.streamID = streamID; self.width = width; self.height = height
        self.orientationDegrees = orientationDegrees; self.ringName = ringName
    }
}
