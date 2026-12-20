import Foundation

/// Where a surface (a tab's content) is shown. Semantic placements: a client maps them to its own idiom (iOS
/// may show `bottom` and `side` in a menu or sheet).
public enum LayoutRegion: String, Codable, Hashable, Sendable, CaseIterable {
    case main, bottom, side

    /// Tolerant: a region from a newer peer decodes as `.main`.
    public init(from decoder: any Decoder) throws {
        self = LayoutRegion(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .main
    }
}

/// A typed tab. The set of kinds grows (simulator, browser, …): a kind this peer doesn't know is kept, not dropped, so an
/// older client never erases a newer client's tab.
public enum Surface: Hashable, Sendable {
    case agent(AgentID)
    case diff
    /// The session's workspace files: a tree and a read-only preview. One per session. Added in 48 (#226).
    case files
    /// The session's settings. One per session. Added in 38.
    case settings
    case terminal(TerminalID)
    /// An agent's background tasks. Added in 24.
    case tasks(AgentID)
    /// A tab of `Session.browserTabs`; wire kind `browser`, `id` the tab's. Added in 46 (#255).
    case browser(BrowserTabID)
    /// A tab of `Session.simulatorTabs`; wire kind `simulator`, `id` the tab's. Added in 67 (#290).
    case simulator(SimulatorTabID)
    /// A tab of `Session.previewTabs`; wire kind `preview`, `id` the tab's. Added in 88 (#475).
    case preview(PreviewTabID)
    /// A tab of `Session.panelTabs`; wire kind `panel`, `id` the tab's. Added in 202 (#1416).
    case panel(PanelTabID)
    /// `kind` is empty when the peer sent none; `extra` holds every other field it sent, so they survive a round trip.
    case unknown(kind: String, id: String?, extra: [String: JSONValue] = [:])
}

extension Surface {
    /// A Home tab (`{"kind":"home"}`, 39-116), retired with the project home session (ADR 0020, #893): it decodes as
    /// `.unknown` like any kind this peer doesn't know; the daemon drops it from stored layouts on load.
    public var isRetiredHome: Bool {
        if case .unknown(let kind, _, _) = self { return kind == "home" }
        return false
    }
}

extension SessionLayout {
    /// The layout without retired Home tabs (`Surface.isRetiredHome`), every other surface and setting kept.
    public func droppingRetiredHome() -> SessionLayout {
        var result = self
        for region in LayoutRegion.allCases {
            result.setSurfaces(surfaces(in: region).filter { !$0.isRetiredHome }, in: region)
        }
        return result
    }
}

extension Surface: Identifiable {
    public var id: String {
        switch self {
        case .agent(let id): "agent:\(id)"
        case .diff: "diff"
        case .files: "files"
        case .settings: "settings"
        case .terminal(let id): "terminal:\(id)"
        case .tasks(let id): "tasks:\(id)"
        case .browser(let id): "browser:\(id)"
        case .simulator(let id): "simulator:\(id)"
        case .preview(let id): "preview:\(id)"
        case .panel(let id): "panel:\(id)"
        case .unknown(let kind, let id, _): "unknown:\(kind):\(id ?? "")"
        }
    }
}

extension Surface: Codable {
    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private static let kindKey = AnyKey("kind")
    private static let idKey = AnyKey("id")

    /// Tolerant: a missing `kind` decodes as an unknown surface with an empty kind, and fields this peer doesn't model
    /// are kept on an unknown surface.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        let kind = try container.decodeIfPresent(String.self, forKey: Self.kindKey) ?? ""
        let rawID = try container.decodeIfPresent(String.self, forKey: Self.idKey)
        switch kind {
        case "agent":
            if let rawID, let id = AgentID(string: rawID) { self = .agent(id) } else { self = try Self.unknown(kind, rawID, container) }
        case "settings":
            self = .settings
        case "diff":
            self = .diff
        case "files":
            self = .files
        case "terminal":
            if let rawID, let id = TerminalID(string: rawID) { self = .terminal(id) } else { self = try Self.unknown(kind, rawID, container) }
        case "tasks":
            if let rawID, let id = AgentID(string: rawID) { self = .tasks(id) } else { self = try Self.unknown(kind, rawID, container) }
        case "browser":
            if let rawID, let id = BrowserTabID(string: rawID) { self = .browser(id) } else { self = try Self.unknown(kind, rawID, container) }
        case "simulator":
            if let rawID, let id = SimulatorTabID(string: rawID) { self = .simulator(id) } else { self = try Self.unknown(kind, rawID, container) }
        case "preview":
            if let rawID, let id = PreviewTabID(string: rawID) { self = .preview(id) } else { self = try Self.unknown(kind, rawID, container) }
        case "panel":
            if let rawID, let id = PanelTabID(string: rawID) { self = .panel(id) } else { self = try Self.unknown(kind, rawID, container) }
        default:
            self = try Self.unknown(kind, rawID, container)
        }
    }

    private static func unknown(_ kind: String, _ id: String?, _ container: KeyedDecodingContainer<AnyKey>) throws -> Surface {
        var extra: [String: JSONValue] = [:]
        for key in container.allKeys where key.stringValue != kindKey.stringValue && key.stringValue != idKey.stringValue {
            extra[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
        }
        return .unknown(kind: kind, id: id, extra: extra)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: AnyKey.self)
        switch self {
        case .agent(let id):
            try container.encode("agent", forKey: Self.kindKey)
            try container.encode(id, forKey: Self.idKey)
        case .settings:
            try container.encode("settings", forKey: Self.kindKey)
        case .diff:
            try container.encode("diff", forKey: Self.kindKey)
        case .files:
            try container.encode("files", forKey: Self.kindKey)
        case .terminal(let id):
            try container.encode("terminal", forKey: Self.kindKey)
            try container.encode(id, forKey: Self.idKey)
        case .tasks(let id):
            try container.encode("tasks", forKey: Self.kindKey)
            try container.encode(id, forKey: Self.idKey)
        case .browser(let id):
            try container.encode("browser", forKey: Self.kindKey)
            try container.encode(id, forKey: Self.idKey)
        case .simulator(let id):
            try container.encode("simulator", forKey: Self.kindKey)
            try container.encode(id, forKey: Self.idKey)
        case .preview(let id):
            try container.encode("preview", forKey: Self.kindKey)
            try container.encode(id, forKey: Self.idKey)
        case .panel(let id):
            try container.encode("panel", forKey: Self.kindKey)
            try container.encode(id, forKey: Self.idKey)
        case .unknown(let kind, let id, let extra):
            for (key, value) in extra { try container.encode(value, forKey: AnyKey(key)) }
            if !kind.isEmpty { try container.encode(kind, forKey: Self.kindKey) }
            try container.encodeIfPresent(id, forKey: Self.idKey)
        }
    }
}

/// A session's open tabs per region, region sizes (fractions of the available height or width) and collapsed flags.
/// The daemon persists it and changes it only through `LayoutOp`. Tab *selection*, window frames and inspector
/// visibility are per client and not part of it.
public struct SessionLayout: Codable, Hashable, Sendable {
    public static let fractionRange: ClosedRange<Double> = 0.1 ... 0.8
    public static let defaultBottomFraction = 0.3
    /// Half the window (#820). Stored layouts keep their fraction; only new ones (and a divider reset) take this.
    public static let defaultSideFraction = 0.5

    public var main: [Surface]
    public var bottom: [Surface]
    public var side: [Surface]
    /// Share of the detail area's height the bottom region takes.
    public var bottomFraction: Double
    /// Share of the window's width the side region (inspector) takes.
    public var sideFraction: Double
    public var bottomCollapsed: Bool
    public var sideCollapsed: Bool

    public init(
        main: [Surface] = [], bottom: [Surface] = [], side: [Surface] = [],
        bottomFraction: Double = SessionLayout.defaultBottomFraction, sideFraction: Double = SessionLayout.defaultSideFraction,
        bottomCollapsed: Bool = false, sideCollapsed: Bool = true
    ) {
        self.main = main
        self.bottom = bottom
        self.side = side
        self.bottomFraction = bottomFraction
        self.sideFraction = sideFraction
        self.bottomCollapsed = bottomCollapsed
        self.sideCollapsed = sideCollapsed
    }

    private enum CodingKeys: String, CodingKey {
        case main, bottom, side, bottomFraction, sideFraction, bottomCollapsed, sideCollapsed
    }

    /// Tolerant: every field is optional on the wire and falls back to its default; fractions are clamped to `fractionRange`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        main = try container.decodeIfPresent([Surface].self, forKey: .main) ?? []
        bottom = try container.decodeIfPresent([Surface].self, forKey: .bottom) ?? []
        side = try container.decodeIfPresent([Surface].self, forKey: .side) ?? []
        bottomFraction = Self.clamped(try container.decodeIfPresent(Double.self, forKey: .bottomFraction), default: Self.defaultBottomFraction)
        sideFraction = Self.clamped(try container.decodeIfPresent(Double.self, forKey: .sideFraction), default: Self.defaultSideFraction)
        bottomCollapsed = try container.decodeIfPresent(Bool.self, forKey: .bottomCollapsed) ?? false
        sideCollapsed = try container.decodeIfPresent(Bool.self, forKey: .sideCollapsed) ?? true
    }

    /// A decoded fraction pulled into `fractionRange`; a missing or non-finite one is the default.
    private static func clamped(_ value: Double?, default fallback: Double) -> Double {
        guard let value, value.isFinite else { return fallback }
        return min(max(value, fractionRange.lowerBound), fractionRange.upperBound)
    }

    /// What a session shows before anyone has changed its layout: agents in main, terminals in the bottom region.
    /// A pure function of the session, so every client derives the same arrangement.
    public static func `default`(for session: Session) -> SessionLayout {
        SessionLayout(
            main: session.agents.map { .agent($0.id) },
            bottom: session.terminals.map { .terminal($0.id) },
            bottomCollapsed: session.terminals.isEmpty
        )
    }

    public func surfaces(in region: LayoutRegion) -> [Surface] {
        switch region {
        case .main: main
        case .bottom: bottom
        case .side: side
        }
    }

    public mutating func setSurfaces(_ surfaces: [Surface], in region: LayoutRegion) {
        switch region {
        case .main: main = surfaces
        case .bottom: bottom = surfaces
        case .side: side = surfaces
        }
    }

    public func region(of surface: Surface) -> LayoutRegion? {
        LayoutRegion.allCases.first { surfaces(in: $0).contains(surface) }
    }

    /// Nil for `.main`, which takes whatever the other regions leave.
    public func fraction(of region: LayoutRegion) -> Double? {
        switch region {
        case .main: nil
        case .bottom: bottomFraction
        case .side: sideFraction
        }
    }

    public func isCollapsed(_ region: LayoutRegion) -> Bool {
        switch region {
        case .main: false
        case .bottom: bottomCollapsed
        case .side: sideCollapsed
        }
    }

    /// This layout after the session changed from `old` to `new`: tabs for agents, terminals, browser, simulator, preview and panel tabs that no
    /// longer exist are dropped, and agents/terminals that appeared (and that the layout doesn't already place) are appended to
    /// their default region. Surfaces of other kinds are kept as they are.
    public func reconciled(from old: Session, to new: Session) -> SessionLayout {
        var result = self
        let liveAgents = Set(new.agents.map(\.id))
        let liveTerminals = Set(new.terminals.map(\.id))
        let liveBrowsers = Set((new.browserTabs ?? []).map(\.id))
        let liveSimulators = Set((new.simulatorTabs ?? []).map(\.id))
        let livePreviews = Set((new.previewTabs ?? []).map(\.id))
        let livePanels = Set((new.panelTabs ?? []).map(\.id))
        for region in LayoutRegion.allCases {
            result.setSurfaces(result.surfaces(in: region).filter { surface in
                switch surface {
                case .agent(let id), .tasks(let id): liveAgents.contains(id)
                case .terminal(let id): liveTerminals.contains(id)
                case .browser(let id): liveBrowsers.contains(id)
                case .simulator(let id): liveSimulators.contains(id)
                case .preview(let id): livePreviews.contains(id)
                case .panel(let id): livePanels.contains(id)
                case .diff, .files, .settings, .unknown: true
                }
            }, in: region)
        }
        let knownAgents = Set(old.agents.map(\.id))
        for agent in new.agents where !knownAgents.contains(agent.id) && result.region(of: .agent(agent.id)) == nil {
            result.main.append(.agent(agent.id))
        }
        let knownTerminals = Set(old.terminals.map(\.id))
        for terminal in new.terminals where !knownTerminals.contains(terminal.id) && result.region(of: .terminal(terminal.id)) == nil {
            result.bottom.append(.terminal(terminal.id))
        }
        return result
    }
}

/// One change to a session's layout. The daemon validates and applies it, then publishes the session.
public enum LayoutOp: Codable, Hashable, Sendable {
    /// Opens `surface` in `region` (at `at`, or at the end). Moves it if it is already open elsewhere.
    case openTab(Surface, in: LayoutRegion, at: Int?)
    case closeTab(Surface)
    case moveTab(Surface, to: LayoutRegion, at: Int?)
    /// Sets a region's size as a fraction (clamped to `SessionLayout.fractionRange`). Not valid for `.main`.
    case setFraction(LayoutRegion, Double)
    /// Not valid for `.main`.
    case setCollapsed(LayoutRegion, Bool)
}

/// One or more ops for a session. The daemon applies them in order as a unit: if any fails, none is applied.
public struct LayoutApplyParams: Codable, Hashable, Sendable {
    /// The most ops one request may carry; the daemon refuses more with `invalidRequest`.
    public static let maxOps = 64

    public var sessionID: SessionID
    public var ops: [LayoutOp]

    public init(sessionID: SessionID, ops: [LayoutOp]) {
        self.sessionID = sessionID
        self.ops = ops
    }

    public init(sessionID: SessionID, op: LayoutOp) {
        self.init(sessionID: sessionID, ops: [op])
    }
}

/// `layout.reveal` params and the `layout.revealed` event payload (81, #67): show one open tab of a session. The daemon
/// refuses a tab that isn't open (`notFound`), un-collapses its region, then pushes `layout.revealed` to every connection
/// that gets the session's `session.upserted`. Nothing is persisted: each window showing the session selects the tab in
/// its region, without moving keyboard focus or raising the window.
public struct LayoutRevealParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var surface: Surface
    /// A preview tab's editor selects this range and scrolls to it (171, #1174); refused (`invalidRequest`) for any other
    /// surface. Malformed reads nil (a plain reveal).
    public var selection: EditorLineRange?

    public init(sessionID: SessionID, surface: Surface, selection: EditorLineRange? = nil) {
        self.sessionID = sessionID
        self.surface = surface
        self.selection = selection
    }

    private enum CodingKeys: String, CodingKey { case sessionID, surface, selection }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        surface = try container.decode(Surface.self, forKey: .surface)
        selection = (try? container.decodeIfPresent(EditorLineRange.self, forKey: .selection)) ?? nil
    }
}
