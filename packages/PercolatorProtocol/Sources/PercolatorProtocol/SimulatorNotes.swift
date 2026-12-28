import Foundation

// Notes on the controls of an app in a simulator tab (#1648, ADR 0069). Added in 252. The notes themselves are `PromptNote`s.

/// A control of an app on a simulator's screen, or a spot on it where the app names none. Every text is the app's: the daemon
/// cleaned it (one line, capped), it is still untrusted. What a person typed into a field is never in it.
public struct AppControl: Codable, Hashable, Sendable {
    public static let maxTextBytes = 500
    public static let maxNameBytes = 200

    /// The app's name; "" when unknown.
    public var app: String
    /// "Button"; "" for a spot.
    public var role: String
    public var label: String
    /// The app's `accessibilityIdentifier`.
    public var identifier: String
    /// Fractions of the displayed screen; a spot has no size.
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    /// Nothing the app names is there.
    public var isSpot: Bool

    public init(
        app: String = "", role: String, label: String = "", identifier: String = "", x: Double, y: Double, width: Double, height: Double,
        isSpot: Bool = false
    ) {
        self.app = app
        self.role = role
        self.label = label
        self.identifier = identifier
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.isSpot = isSpot
    }

    public static func spot(x: Double, y: Double, app: String = "") -> AppControl {
        AppControl(app: app, role: "", x: x, y: y, width: 0, height: 0, isSpot: true)
    }

    /// `element` of `app`, cleaned.
    init(_ element: SimulatorUIElement, app: String?) {
        self.init(
            app: Self.name(app), role: ForeignText.line(element.role, max: Self.maxNameBytes),
            label: ForeignText.line(element.label ?? "", max: Self.maxTextBytes),
            identifier: ForeignText.line(element.identifier ?? "", max: Self.maxNameBytes),
            x: element.x, y: element.y, width: element.w, height: element.h)
    }

    static func name(_ app: String?) -> String { ForeignText.line(app ?? "", max: maxNameBytes) }

    var textBytes: Int { [app, role, label, identifier].reduce(0) { $0 + $1.utf8.count } }

    private static let placeTolerance = 0.005

    /// Where it is on the screen is the same, give or take a point.
    public func isPlaced(as other: AppControl) -> Bool {
        abs(x - other.x) <= Self.placeTolerance && abs(y - other.y) <= Self.placeTolerance
            && abs(width - other.width) <= Self.placeTolerance && abs(height - other.height) <= Self.placeTolerance
    }

    /// What tells it from the app's other controls, whatever its place.
    fileprivate func isNamed(as other: AppControl) -> Bool {
        guard role == other.role else { return false }
        if !identifier.isEmpty || !other.identifier.isEmpty { return identifier == other.identifier }
        return label == other.label
    }

    fileprivate func contains(x: Double, y: Double) -> Bool {
        x >= self.x && y >= self.y && x <= self.x + width && y <= self.y + height
    }

    /// `other` lies in it, and is not as large.
    fileprivate func surrounds(_ other: AppControl) -> Bool {
        let slack = Self.placeTolerance
        return other.x >= x - slack && other.y >= y - slack && other.x + other.width <= x + width + slack
            && other.y + other.height <= y + height + slack && other.area < area && !other.isPlaced(as: self)
    }

    fileprivate var area: Double { width * height }
}

/// The screen of a simulator a note was taken on.
public struct DeviceScreen: Codable, Hashable, Sendable {
    public var udid: String
    /// The device's name.
    public var name: String
    /// Points, as displayed (turned with the device).
    public var width: Double
    public var height: Double
    /// `SimulatorUITree.mark(of:)` then: what no name tells apart shows its pin only while the screen still has it.
    public var mark: String?

    public init(udid: String, name: String, width: Double, height: Double, mark: String? = nil) {
        self.udid = udid
        self.name = name
        self.width = width
        self.height = height
        self.mark = mark
    }
}

/// THE rules for which control a note is on, for the daemon that takes the note and the clients that point and pin.
extension SimulatorUITree {
    /// Every control, cleaned.
    public var controls: [AppControl] { elements.map { AppControl($0, app: app) } }

    /// The smallest control at a point (of two alike the one drawn later); nil: the app names nothing there.
    public func control(atX x: Double, y: Double) -> AppControl? {
        controls.filter { $0.contains(x: x, y: y) }.reduce(nil) { best, next in
            guard let best else { return next }
            return next.area <= best.area ? next : best
        }
    }

    /// A point of the app in front the app names nothing at.
    public func spot(atX x: Double, y: Double) -> AppControl { .spot(x: x, y: y, app: AppControl.name(app)) }

    /// False only when both name an app and it isn't the same.
    public func isSameApp(as other: SimulatorUITree) -> Bool {
        let (mine, others) = (AppControl.name(app), AppControl.name(other.app))
        return mine.isEmpty || others.isEmpty || mine == others
    }

    /// The next larger control around `control`.
    public func larger(than control: AppControl) -> AppControl? {
        controls.filter { $0.surrounds(control) }.min { $0.area < $1.area }
    }

    /// The largest control inside `control` that is at the point; without a point, the first of the largest.
    public func smaller(than control: AppControl, x: Double? = nil, y: Double? = nil) -> AppControl? {
        let inside = controls.filter { control.surrounds($0) }
        guard let x, let y else { return inside.max { $0.area < $1.area } }
        return inside.filter { $0.contains(x: x, y: y) }.max { $0.area < $1.area }
    }

    private func alike(_ control: AppControl) -> [AppControl] {
        guard !control.isSpot, control.app.isEmpty || AppControl.name(app).isEmpty || control.app == AppControl.name(app) else { return [] }
        return controls.filter { $0.isNamed(as: control) }
    }

    /// Where `control` is now, however long ago it was seen: by identifier, else by type and label. Nil: gone, another app's,
    /// or not to be told apart (a place says nothing: a list scrolled by a row shows another one's there).
    public func find(_ control: AppControl) -> AppControl? {
        let alike = alike(control)
        return alike.count == 1 && !(control.identifier.isEmpty && control.label.isEmpty) ? alike[0] : nil
    }

    /// Where `control`, on the screen a moment ago (`earlier`), is now: also by its place, among several alike or when its
    /// words changed (a timer).
    public func follow(_ control: AppControl, from earlier: SimulatorUITree? = nil) -> AppControl? {
        let alike = alike(control)
        if let still = alike.first(where: { $0.isPlaced(as: control) }) { return still }
        if !alike.isEmpty {
            // The one left of several may be another.
            if let earlier, earlier.find(control) == nil { return nil }
            return find(control)
        }
        guard !control.isSpot, control.identifier.isEmpty, isSameApp(as: SimulatorUITree(width: width, height: height, elements: [], app: control.app))
        else { return nil }
        return controls.first { $0.role == control.role && $0.identifier.isEmpty && $0.isPlaced(as: control) }
    }

    /// What a note on `control` keeps of this screen (`DeviceScreen.mark`); nil: its name is enough to `find` it.
    public func mark(of control: AppControl) -> String? { find(control) == nil ? mark : nil }

    /// Changes when the app, the screen's size or a control's name or place does, not when a value does. Stable over builds
    /// (FNV-1a), since notes keep it.
    public var mark: String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func add(_ text: String) {
            for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
            hash = (hash ^ 0xff) &* 0x100_0000_01b3
        }
        add(AppControl.name(app))
        add("\(width)x\(height)")
        for control in controls {
            for text in [control.role, control.label, control.identifier] { add(text) }
            for place in [control.x, control.y, control.width, control.height] {
                add(place.isFinite ? String(Int((min(max(place, -10), 10) * 1000).rounded())) : "")
            }
        }
        return String(hash, radix: 16)
    }
}

/// Text another program wrote (a web page, an app on a simulator), before anything shows it or an agent reads it.
public enum ForeignText {
    /// `text` on one line, at most `max` UTF-8 bytes: line breaks and controls become spaces; characters that show nothing
    /// or turn the reading direction (format, unassigned, private use) go.
    public static func line(_ text: String, max: Int) -> String {
        var line = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: line.append(" ")
            case .format, .surrogate, .unassigned, .privateUse: continue
            default: line.append(scalar)
            }
        }
        let kept = String(line)
        guard kept.utf8.count > max else { return kept }
        var bytes = 0
        return String(kept.prefix { character in
            bytes += character.utf8.count
            return bytes <= max
        })
    }
}

/// `simulator.notes` (event and result): a tab's unsent notes, in the order added. The newest replaces the others.
public struct SimulatorNotes: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: SimulatorTabID
    public var notes: [PromptNote]

    public init(sessionID: SessionID, tabID: SimulatorTabID, notes: [PromptNote]) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey { case sessionID, tabID, notes }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        tabID = try container.decode(SimulatorTabID.self, forKey: .tabID)
        notes = container.decodeLossyList(PromptNote.self, forKey: .notes, limit: PromptNotes.maxNotes) ?? []
    }
}

/// `simulator.notes.list` and `simulator.notes.clear`.
public struct SimulatorNotesTarget: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: SimulatorTabID

    public init(sessionID: SessionID, tabID: SimulatorTabID) {
        self.sessionID = sessionID
        self.tabID = tabID
    }
}

/// `simulator.notes.add`: the daemon reads the screen and captures it itself. The control at the point, or `control` where the
/// person picked another one (only what finds it counts, never its words).
public struct SimulatorNoteAddParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: SimulatorTabID
    /// The device the person points at: the tab may show another one by now.
    public var udid: String
    /// Fractions of the displayed screen.
    public var x: Double
    public var y: Double
    public var control: AppControl?
    public var text: String

    public init(sessionID: SessionID, tabID: SimulatorTabID, udid: String, x: Double, y: Double, control: AppControl? = nil, text: String) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.udid = udid
        self.x = x
        self.y = y
        self.control = control
        self.text = text
    }
}

/// `simulator.notes.edit`: the note's new text.
public struct SimulatorNoteEditParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: SimulatorTabID
    public var id: String
    public var text: String

    public init(sessionID: SessionID, tabID: SimulatorTabID, id: String, text: String) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.id = id
        self.text = text
    }
}

/// `simulator.notes.remove`.
public struct SimulatorNoteTarget: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: SimulatorTabID
    public var id: String

    public init(sessionID: SessionID, tabID: SimulatorTabID, id: String) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.id = id
    }
}

/// `simulator.notes.setAgent`: who the tab's notes go to; nil goes back to the default (`NotedTab.noteRecipient`).
public struct SimulatorNoteAgentParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: SimulatorTabID
    public var agentID: AgentID?

    public init(sessionID: SessionID, tabID: SimulatorTabID, agentID: AgentID?) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.agentID = agentID
    }
}

/// `simulator.notes.send`: as `BrowserNoteSendParams`.
public struct SimulatorNoteSendParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: SimulatorTabID
    public var message: String?
    /// The agent the person last viewed: used only when the tab has no recipient of its own.
    public var lastViewed: AgentID?
    public var delivery: PromptDelivery?

    public init(sessionID: SessionID, tabID: SimulatorTabID, message: String? = nil, lastViewed: AgentID? = nil, delivery: PromptDelivery? = nil) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.message = message
        self.lastViewed = lastViewed
        self.delivery = delivery
    }

    private enum CodingKeys: String, CodingKey { case sessionID, tabID, message, lastViewed, delivery }

    /// An unknown `delivery` reads as nil, so the message queues instead of failing the request.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        tabID = try container.decode(SimulatorTabID.self, forKey: .tabID)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        lastViewed = try container.decodeIfPresent(AgentID.self, forKey: .lastViewed)
        delivery = (try? container.decodeIfPresent(PromptDelivery.self, forKey: .delivery)) ?? nil
    }
}

/// A tab that takes notes: a browser's or a simulator's.
public protocol NotedTab: Sendable {
    var openedBy: AgentID? { get }
    var notesAgent: AgentID? { get }
    var noteCount: Int? { get }
}

extension BrowserTab: NotedTab {}
extension SimulatorTab: NotedTab {}

extension NotedTab {
    /// THE rule for who a tab's notes go to: the agent picked for the tab (nil once it closed: the person picks again, the
    /// notes never go to one they didn't choose), else the one that opened it, else `lastViewed`, each only while it is one
    /// of `agents`.
    public func noteRecipient(among agents: [Agent], lastViewed: AgentID?) -> AgentID? {
        let candidates = notesAgent.map { [$0] } ?? [openedBy, lastViewed].compactMap(\.self)
        return candidates.first { id in agents.contains { $0.id == id } }
    }
}
