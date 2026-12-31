import Foundation

/// A panel tab of a session (ADR 0050): `Surface.panel(id)` shows it. The daemon stores it with the session; closing its
/// surface (`layout.apply` `closeTab`) removes it. Added in 202 (#1416).
public struct PanelTab: Codable, Hashable, Sendable, Identifiable {
    /// At most this many panel tabs per session.
    public static let maxTabs = 32
    /// `props` and `state` each encode to at most this many bytes of JSON.
    public static let maxJSONBytes = 16 * 1024

    public var id: PanelTabID
    /// The panel's name (its folder's name); the session's scope decides which definition it runs.
    public var panel: String
    /// What the opener passed in (`panel.open`), handed to every run.
    public var props: [String: JSONValue]?
    /// The toolbar's values by control id (`panel.setState`); nil until one changes.
    public var state: [String: JSONValue]?
    /// The manifest's title as the last run read it; nil before one (clients show `panel`). Malformed reads nil. Added in
    /// 204 (#1419).
    public var title: String?
    /// The manifest's SF Symbol as the last run read it. Added in 204 (#1419).
    public var symbol: String?
    /// The last good tree's badge (`PanelTree.badge`), drawn on the tab even while it is hidden. Added in 204 (#1419).
    public var badge: PanelBadge?
    /// The person's columns by table id (`panel.setColumns`), at most `maxJSONBytes` in all; nil until one changes. Never part of
    /// a run. Added in 265 (#1567).
    public var tables: [String: PanelTableColumns]?

    public init(
        id: PanelTabID, panel: String, props: [String: JSONValue]? = nil, state: [String: JSONValue]? = nil,
        title: String? = nil, symbol: String? = nil, badge: PanelBadge? = nil, tables: [String: PanelTableColumns]? = nil
    ) {
        self.id = id
        self.panel = panel
        self.props = props
        self.state = state
        self.title = title
        self.symbol = symbol
        self.badge = badge
        self.tables = tables
    }

    private enum CodingKeys: String, CodingKey { case id, panel, props, state, title, symbol, badge, tables }

    /// Tolerant: malformed `props` or `state` read nil; an empty `panel` fails the tab.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(PanelTabID.self, forKey: .id)
        panel = try container.decode(String.self, forKey: .panel)
        guard !panel.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .panel, in: container, debugDescription: "A panel tab needs a panel")
        }
        props = container.lossy(forKey: .props)
        state = container.lossy(forKey: .state)
        title = container.lossy(forKey: .title)
        symbol = container.lossy(forKey: .symbol)
        badge = container.lossy(forKey: .badge)
        tables = (container.lossy(forKey: .tables) as [String: LossyElement<PanelTableColumns>]?)?.compactMapValues(\.value)
    }

    /// Whether `value` fits `maxJSONBytes` once encoded.
    public static func fits(_ value: [String: JSONValue]) -> Bool { size(of: value) <= maxJSONBytes }

    /// The same for the columns of its tables together.
    public static func fits(tables: [String: PanelTableColumns]) -> Bool { size(of: tables) <= maxJSONBytes }

    private static func size(of value: some Encodable) -> Int { (try? JSONEncoder().encode(value))?.count ?? .max }
}

/// `panel.open`'s params; answered `.panelTab`. `region` nil = `SessionLayout.openingRegion`'s choice. Added in 202 (#1416).
public struct PanelOpenParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var panel: String
    public var props: [String: JSONValue]?
    public var region: LayoutRegion?

    public init(sessionID: SessionID, panel: String, props: [String: JSONValue]? = nil, region: LayoutRegion? = nil) {
        self.sessionID = sessionID
        self.panel = panel
        self.props = props
        self.region = region
    }
}

/// One panel tab of a session: `panel.view`'s and `panel.refresh`'s params. Added in 202 (#1416).
public struct PanelTabTarget: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: PanelTabID

    public init(sessionID: SessionID, tabID: PanelTabID) {
        self.sessionID = sessionID
        self.tabID = tabID
    }
}

/// `panel.setState`: replace a panel tab's toolbar values (`PanelTab.state`); answered `.accepted`, then the session's
/// upsert and a rerun. Added in 202 (#1416).
public struct PanelSetStateParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: PanelTabID
    public var state: [String: JSONValue]

    public init(sessionID: SessionID, tabID: PanelTabID, state: [String: JSONValue]) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.state = state
    }
}

/// `panel.act`: what a person did in a panel; answered `.panelActed` once the click's work is done (207; `.accepted`
/// before), with `panel.view` events meanwhile. Person only: never from a tool connection. Added in 202 (#1416).
public struct PanelActParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: PanelTabID
    public var input: PanelUserInput
    /// What the click's progress is shown on (`PanelView.acts`): the clicked control's accessibility id
    /// (`panel-action-<owner>-<n>`, `panel-toolbar-<id>`, `panel-check-<row>`, `panel-card-<card>`, …), in a row's or
    /// card's detail followed by `@` and that row's or card's id; a pick sends its click's. Nil: not shown. Added in 207 (#1424).
    public var key: String?

    public init(sessionID: SessionID, tabID: PanelTabID, input: PanelUserInput, key: String? = nil) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.input = input
        self.key = key
    }

    private enum CodingKeys: String, CodingKey { case sessionID, tabID, input, key }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        tabID = try container.decode(PanelTabID.self, forKey: .tabID)
        input = try container.decode(PanelUserInput.self, forKey: .input)
        key = container.lossy(forKey: .key)
    }
}

/// `panel.trust`: the person approves the project panel `panel` of the session's project at `hash`, the folder hash a
/// `PanelView.approval` showed them; answered `.accepted`, then reruns. A hash that is no longer the folder's fails
/// `panelUntrusted` (the folder changed after it was shown). Person only: never from a tool connection. Added in 203 (#1417).
/// From Settings (#1429) it names the project instead (`projectID`, the panel in its root checkout); exactly one of the
/// two is set, else `invalidRequest`. `projectID` added in 213.
public struct PanelTrustParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID?
    public var projectID: ProjectID?
    public var panel: String
    public var hash: String

    public init(sessionID: SessionID, panel: String, hash: String) {
        self.sessionID = sessionID
        self.panel = panel
        self.hash = hash
    }

    public init(projectID: ProjectID, panel: String, hash: String) {
        self.projectID = projectID
        self.panel = panel
        self.hash = hash
    }
}

/// A project panel waiting for the person's approval ("Approve to run"): its folder and the hash `panel.trust` approves.
/// Added in 203 (#1417).
public struct PanelApproval: Codable, Hashable, Sendable {
    public var panel: String
    /// The panel's folder, absolute.
    public var path: String
    /// The folder's hash (lowercase SHA-256 hex) as the daemon read it.
    public var hash: String
    /// A changed folder of a panel approved before (re-prompt), not a first approval.
    public var changed: Bool
    /// The manifest's `capabilities` as written: the effectful verbs its clicks may run, shown with "Approve to run"; nil
    /// from an older daemon. Added in 215 (#1478).
    public var capabilities: [String]?

    public init(panel: String, path: String, hash: String, changed: Bool = false, capabilities: [String]? = nil) {
        self.panel = panel
        self.path = path
        self.hash = hash
        self.changed = changed
        self.capabilities = capabilities
    }

    private enum CodingKeys: String, CodingKey { case panel, path, hash, changed, capabilities }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        panel = try container.decode(String.self, forKey: .panel)
        path = try container.decode(String.self, forKey: .path)
        hash = try container.decode(String.self, forKey: .hash)
        changed = container.lossy(forKey: .changed) ?? false
        capabilities = container.lossy(forKey: .capabilities)
    }
}

/// A card dragged to a column (`PanelBoard.move`).
public struct PanelMove: Codable, Hashable, Sendable {
    /// The board's `move` callback id.
    public var callback: String
    public var card: String
    public var from: String
    public var to: String
    /// The card's position in `to`.
    public var index: Int

    public init(callback: String, card: String, from: String, to: String, index: Int) {
        self.callback = callback
        self.card = card
        self.from = from
        self.to = to
        self.index = index
    }
}

/// What a person did in a panel, as a client reports it. The daemon runs a verb only from one of these (ADR 0050), never
/// because a program printed it. Strict: a kind this daemon doesn't know fails the request. Added in 202 (#1416).
public enum PanelUserInput: Hashable, Sendable {
    /// A click on an action (toolbar, row, tile, card, detail, empty state). `rows`: the row (or tile/card) it belongs to,
    /// or the selection a toolbar button acts on.
    case action(PanelVerb, rows: [String]?)
    /// A form's submit with its values by field id.
    case submit(form: String, action: PanelVerb, values: [String: JSONValue])
    /// A row's checkbox flipped to `value`.
    case check(row: String, value: Bool, action: PanelVerb)
    case move(PanelMove)
    /// A `lazyDetail` row (or card, 234: `row` is its id) was selected.
    case detail(row: String)
    /// The client loads a lazy detail again by itself: a new tree left out the one it shows. Nobody clicked, so the
    /// daemon runs no `then` of the answer (ADR 0050). Sent from `ProtocolVersion.panelDetailReload` on (#1566).
    case reloadDetail(row: String)
    /// The person's project for a `session.create` the daemon answered `pickProject` (`token`). Added in 207 (#1424).
    case pick(token: String, project: ProjectID)
    /// A click on a link in a detail's Markdown: the daemon opens it as `open.url`. Added in 253 (#1659).
    case link(url: String)
}

extension PanelUserInput: Codable {
    private enum CodingKeys: String, CodingKey { case kind, action, rows, form, values, row, value, move, token, project, url }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "action":
            self = .action(
                try container.decode(PanelVerb.self, forKey: .action), rows: try container.decodeIfPresent([String].self, forKey: .rows))
        case "submit":
            self = .submit(
                form: try container.decode(String.self, forKey: .form), action: try container.decode(PanelVerb.self, forKey: .action),
                values: try container.decode([String: JSONValue].self, forKey: .values))
        case "check":
            self = .check(
                row: try container.decode(String.self, forKey: .row), value: try container.decode(Bool.self, forKey: .value),
                action: try container.decode(PanelVerb.self, forKey: .action))
        case "move":
            self = .move(try container.decode(PanelMove.self, forKey: .move))
        case "detail":
            self = .detail(row: try container.decode(String.self, forKey: .row))
        case "reloadDetail":
            self = .reloadDetail(row: try container.decode(String.self, forKey: .row))
        case "pick":
            self = .pick(token: try container.decode(String.self, forKey: .token), project: try container.decode(ProjectID.self, forKey: .project))
        case "link":
            self = .link(url: try container.decode(String.self, forKey: .url))
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown panel input \(kind)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .action(let action, let rows):
            try container.encode("action", forKey: .kind)
            try container.encode(action, forKey: .action)
            try container.encodeIfPresent(rows, forKey: .rows)
        case .submit(let form, let action, let values):
            try container.encode("submit", forKey: .kind)
            try container.encode(form, forKey: .form)
            try container.encode(action, forKey: .action)
            try container.encode(values, forKey: .values)
        case .check(let row, let value, let action):
            try container.encode("check", forKey: .kind)
            try container.encode(row, forKey: .row)
            try container.encode(value, forKey: .value)
            try container.encode(action, forKey: .action)
        case .move(let move):
            try container.encode("move", forKey: .kind)
            try container.encode(move, forKey: .move)
        case .detail(let row):
            try container.encode("detail", forKey: .kind)
            try container.encode(row, forKey: .row)
        case .reloadDetail(let row):
            try container.encode("reloadDetail", forKey: .kind)
            try container.encode(row, forKey: .row)
        case .pick(let token, let project):
            try container.encode("pick", forKey: .kind)
            try container.encode(token, forKey: .token)
            try container.encode(project, forKey: .project)
        case .link(let url):
            try container.encode("link", forKey: .kind)
            try container.encode(url, forKey: .url)
        }
    }
}

/// What a panel tab shows: its last good tree, whether a run is going, and the last run's failure. `panel.view`'s answer
/// and event (full replacement, newest wins per tab). Added in 202 (#1416).
public struct PanelView: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: PanelTabID
    /// The last tree a run printed; nil before the first good run. A failed run keeps it.
    public var tree: PanelTree?
    /// A run is going.
    public var running: Bool
    /// The last run failed; nil once one succeeds.
    public var error: PanelRunError?
    /// When `tree` was printed.
    public var updatedAt: Date?
    /// The panel is a project panel the person hasn't approved at its folder's current hash: it doesn't run until
    /// `panel.trust`. Malformed reads nil. Added in 203 (#1417).
    public var approval: PanelApproval?
    /// The panel's folder on its host, absolute (Reveal Source); nil while no definition was found. Added in 204 (#1419).
    public var folder: String?
    /// Why nothing can run at all, beyond `error`'s text: clients draw a placeholder instead of the tree. Unknown or
    /// malformed reads nil (the plain error banner). Added in 204 (#1419).
    public var problem: PanelProblem?
    /// Each click in progress or failed, by its `PanelActParams.key`; nil = none. Malformed entries are dropped. Added in
    /// 207 (#1424).
    public var acts: [String: PanelActState]?
    /// How the panel stands to the bundled one of its name (#1430), as the tab's last run found it. Added in 224.
    public var customization: PanelCustomization?
    /// The hosts whose images the person allowed in this panel (ADR 0071), sorted; nil from a daemon that fetches none, and
    /// until the tab's panel is known. Added in 259 (#1663).
    public var imageHosts: [String]?

    public init(
        sessionID: SessionID, tabID: PanelTabID, tree: PanelTree? = nil, running: Bool = false, error: PanelRunError? = nil,
        updatedAt: Date? = nil, approval: PanelApproval? = nil, folder: String? = nil, problem: PanelProblem? = nil,
        acts: [String: PanelActState]? = nil, customization: PanelCustomization? = nil, imageHosts: [String]? = nil
    ) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.tree = tree
        self.running = running
        self.error = error
        self.updatedAt = updatedAt
        self.approval = approval
        self.folder = folder
        self.problem = problem
        self.acts = acts
        self.customization = customization
        self.imageHosts = imageHosts
    }

    private enum CodingKeys: String, CodingKey { case sessionID, tabID, tree, running, error, updatedAt, approval, folder, problem, acts, customization, imageHosts }

    /// Tolerant: a tree, error or date that doesn't decode reads nil, a missing `running` false.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        tabID = try container.decode(PanelTabID.self, forKey: .tabID)
        tree = container.lossy(forKey: .tree)
        running = container.lossy(forKey: .running) ?? false
        error = container.lossy(forKey: .error)
        updatedAt = container.lossy(forKey: .updatedAt)
        approval = container.lossy(forKey: .approval)
        folder = container.lossy(forKey: .folder)
        problem = container.lossy(forKey: .problem)
        acts = container.decodeLossyActs(forKey: .acts)
        customization = container.lossy(forKey: .customization)
        imageHosts = container.lossy(forKey: .imageHosts)
    }
}

/// A panel tab that can't run: the session's scope holds no panel of that name, or its manifest wants a newer
/// `panelAPI` than this daemon's (`PanelTree.currentAPI`). Added in 204 (#1419).
public enum PanelProblem: String, Codable, Hashable, Sendable, CaseIterable {
    case notFound, needsNewer
}

/// Why a panel run failed: shown as a banner over the last good tree.
public struct PanelRunError: Codable, Hashable, Sendable {
    public var message: String
    /// The tail of the program's standard error.
    public var stderr: String?
    /// The program's exit status; nil when it didn't exit (timeout, output cap, a tree that didn't validate).
    public var exitCode: Int32?
    public var at: Date

    public init(message: String, stderr: String? = nil, exitCode: Int32? = nil, at: Date) {
        self.message = message
        self.stderr = stderr
        self.exitCode = exitCode
        self.at = at
    }
}

extension KeyedDecodingContainer {
    /// `Session.panelTabs`, tolerantly: bad entries dropped, a repeated id keeps the first; nil when absent, not a list, or
    /// nothing is left.
    func decodeLossyPanelTabs(forKey key: Key) -> [PanelTab]? {
        guard let all = decodeLossyList(PanelTab.self, forKey: key) else { return nil }
        var seen = Set<PanelTabID>()
        let kept = all.filter { seen.insert($0.id).inserted }
        return kept.isEmpty ? nil : kept
    }
}
