import Foundation

/// `panel.list`: the panels the session's scope offers (bundled, host, its project's), answered `.panels`, sorted by
/// name. Agents' `panel_list` (#1426); a tool may list only its own session's. Added in 209 (#1426).
public struct PanelListParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID

    public init(sessionID: SessionID) {
        self.sessionID = sessionID
    }
}

/// One panel a session can open (`panel.list`). Added in 209 (#1426).
public struct PanelInfo: Codable, Hashable, Sendable {
    /// Where the panel is defined; a project panel shadows a host one, a host one a bundled one.
    public enum Source: String, Codable, Hashable, Sendable, CaseIterable {
        case bundled, host, project
    }

    /// The folder's name: what `panel.open` and `panel.check` take.
    public var name: String
    /// The manifest's; nil when `panel.json` doesn't parse.
    public var title: String?
    public var symbol: String?
    /// Nil: a source this peer doesn't know.
    public var source: Source?
    /// The panel's folder on its host, absolute.
    public var folder: String
    /// Why `panel.json` doesn't parse; nil when it does.
    public var error: String?
    /// A project panel the person hasn't approved at its folder's current hash: it doesn't run until they do.
    public var needsApproval: Bool
    /// What an opener asks for before `panel.open`, with the values to prefill: the props marked `ask` and their values in
    /// force (before 218: every declared prop and its default); nil when there are none. Only the asked ones, so an app from
    /// before 218 doesn't ask for silent props either. Added in 212 (#1428).
    public var props: [String: JSONValue]?
    /// `panel.catalog` only: the weaker source a panel of the same name is defined in, which this one replaces (a host
    /// panel over a bundled one, a project panel over a host or bundled one); nil when it replaces none. Added in 213 (#1429).
    public var shadows: Source?
    /// The manifest's `refresh`; nil when it declares none or doesn't parse. `panel.catalog` only before 233 (#1568). Added
    /// in 213 (#1429).
    public var refresh: PanelRefreshInfo?
    /// `panel.catalog` only: this panel's last run on the host since the daemon started (a tab's or a check's); nil when
    /// none. Added in 213 (#1429).
    public var lastRun: PanelLastRun?
    /// `panel.catalog` only: what `panel.trust` approves, for a project panel that `needsApproval` and whose folder could
    /// be read. Added in 213 (#1429).
    public var approval: PanelApproval?
    /// The manifest's `capabilities`: the effectful verbs its clicks may run (`panel.json`, #1478), as written; nil when
    /// `panel.json` doesn't parse. Added in 215 (#1478).
    public var capabilities: [String]?
    /// The declared props by name, each with its default and how it is edited (#1486); nil when the manifest declares none
    /// or from an older daemon. Added in 218.
    public var propFields: [PanelProp]?
    /// The value in force of every declared prop: the one set in Settings, else the default (#1486). Added in 218.
    public var propValues: [String: JSONValue]?
    /// `panel.catalog` only: how the panel stands to the bundled one of its name (#1430). Added in 224.
    public var customization: PanelCustomization?
    /// The hosts whose images the person allowed in this panel's details (ADR 0071), sorted; nil from an older daemon and for
    /// tools. Added in 259 (#1663).
    public var imageHosts: [String]?

    public init(
        name: String, title: String? = nil, symbol: String? = nil, source: Source?, folder: String, error: String? = nil,
        needsApproval: Bool = false, props: [String: JSONValue]? = nil, shadows: Source? = nil, refresh: PanelRefreshInfo? = nil,
        lastRun: PanelLastRun? = nil, approval: PanelApproval? = nil, capabilities: [String]? = nil, propFields: [PanelProp]? = nil,
        propValues: [String: JSONValue]? = nil, customization: PanelCustomization? = nil, imageHosts: [String]? = nil
    ) {
        self.name = name
        self.title = title
        self.symbol = symbol
        self.source = source
        self.folder = folder
        self.error = error
        self.needsApproval = needsApproval
        self.props = props
        self.shadows = shadows
        self.refresh = refresh
        self.lastRun = lastRun
        self.approval = approval
        self.capabilities = capabilities
        self.propFields = propFields
        self.propValues = propValues
        self.customization = customization
        self.imageHosts = imageHosts
    }

    private enum CodingKeys: String, CodingKey {
        case name, title, symbol, source, folder, error, needsApproval, props, shadows, refresh, lastRun, approval, capabilities, propFields
        case propValues, customization, imageHosts
    }

    /// Tolerant: an unknown source and malformed optional fields read nil, a missing `needsApproval` false.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        folder = try container.decode(String.self, forKey: .folder)
        title = container.lossy(forKey: .title)
        symbol = container.lossy(forKey: .symbol)
        source = container.lossy(forKey: .source)
        error = container.lossy(forKey: .error)
        needsApproval = container.lossy(forKey: .needsApproval) ?? false
        props = container.lossy(forKey: .props)
        shadows = container.lossy(forKey: .shadows)
        refresh = container.lossy(forKey: .refresh)
        lastRun = container.lossy(forKey: .lastRun)
        approval = container.lossy(forKey: .approval)
        capabilities = container.lossy(forKey: .capabilities)
        propFields = container.decodeLossyList(PanelProp.self, forKey: .propFields)
        propValues = container.lossy(forKey: .propValues)
        customization = container.lossy(forKey: .customization)
        imageHosts = container.lossy(forKey: .imageHosts)
    }
}

/// `panel.catalog`: the panels defined in one scope of the host, for Settings > Panels (#1429): without `projectID` the
/// bundled and host ones, with it the project's own (`.percolator/panels` in its root checkout). Answered `.panels`,
/// sorted by name, each with `shadows`, `refresh`, `lastRun` and (project) `approval`. Runs nothing. Person only: never
/// from a tool connection. Added in 213 (#1429).
public struct PanelCatalogParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID?

    public init(projectID: ProjectID? = nil) {
        self.projectID = projectID
    }
}

/// A manifest's `refresh` as Settings shows it (#1429): the interval in seconds (clamped as the daemon applies it) and the
/// hidden-tab mode it declares. Added in 213.
public struct PanelRefreshInfo: Codable, Hashable, Sendable {
    /// Nil: no timer.
    public var every: Int?
    /// Nil: a mode this peer doesn't know.
    public var hidden: PanelRefreshMode?

    public init(every: Int? = nil, hidden: PanelRefreshMode? = nil) {
        self.every = every
        self.hidden = hidden
    }

    private enum CodingKeys: String, CodingKey { case every, hidden }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        every = container.lossy(forKey: .every)
        hidden = container.lossy(forKey: .hidden)
    }
}

/// A panel's last run (#1429): a tab's or a `panel.check`'s, memory only. Added in 213.
public struct PanelLastRun: Codable, Hashable, Sendable {
    public var at: Date
    /// How long the program ran; nil when it didn't (a bad manifest, an unreadable folder).
    public var milliseconds: Int?
    /// Why it failed; nil when it printed a good tree.
    public var error: PanelRunError?
    /// The tail of its standard error, on success too.
    public var stderr: String?
    /// What the author should fix that doesn't stop the panel (`PanelCheckResult.warnings`); nil when none. Added in 215 (#1478).
    public var warnings: [String]?

    public init(at: Date, milliseconds: Int? = nil, error: PanelRunError? = nil, stderr: String? = nil, warnings: [String]? = nil) {
        self.at = at
        self.milliseconds = milliseconds
        self.error = error
        self.stderr = stderr
        self.warnings = warnings
    }

    private enum CodingKeys: String, CodingKey { case at, milliseconds, error, stderr, warnings }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        at = try container.decode(Date.self, forKey: .at)
        milliseconds = container.lossy(forKey: .milliseconds)
        error = container.lossy(forKey: .error)
        stderr = container.lossy(forKey: .stderr)
        warnings = container.lossy(forKey: .warnings)
    }
}

/// `panel.check`: runs the session's panel `panel` once with `event` (default `{"kind": "open"}`), `state` and `props`,
/// as a tab of it would, without a tab: no view changes, no verb runs (a printed `then` comes back in the tree only).
/// A project panel the person hasn't approved doesn't run (`PanelCheckResult.approval`). Answered `.panelChecked`; an unknown
/// panel fails `panelNotFound`. Agents' `panel_check` (#1426). Added in 209 (#1426).
public struct PanelCheckParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var panel: String
    public var props: [String: JSONValue]?
    public var state: [String: JSONValue]?
    public var event: JSONValue?
    /// Ask a connected Mac app for a picture of the tree (ADR 0052); nil = text only. Added in 211 (#1427).
    public var screenshot: PanelPictureRequest?

    public init(
        sessionID: SessionID, panel: String, props: [String: JSONValue]? = nil, state: [String: JSONValue]? = nil, event: JSONValue? = nil,
        screenshot: PanelPictureRequest? = nil
    ) {
        self.sessionID = sessionID
        self.panel = panel
        self.props = props
        self.state = state
        self.event = event
        self.screenshot = screenshot
    }
}

/// What one `panel.check` run came to: the validated tree, or why there is none. Added in 209 (#1426).
public struct PanelCheckResult: Codable, Hashable, Sendable {
    /// The tree the program printed, validated against the manifest's `panelAPI`, `then` included; nil when the run failed
    /// or didn't happen.
    public var tree: PanelTree?
    /// The run failed (exit status, timeout, output cap, a tree that didn't decode or validate, a bad `panel.json`).
    public var error: PanelRunError?
    /// The tail of the program's standard error, on success too.
    public var stderr: String?
    /// How long the program ran, in milliseconds; nil when it didn't run.
    public var milliseconds: Int?
    /// A project panel waiting for the person's approval: nothing ran.
    public var approval: PanelApproval?
    /// Why nothing can run at all (`needsNewer`); nil otherwise.
    public var problem: PanelProblem?
    /// The PNG a Mac app drew of `tree`, when `screenshot` asked for one and it came. Added in 211 (#1427).
    public var picture: Data?
    /// Why a picture `screenshot` asked for didn't come (no Mac app connected, timed out, ...). Added in 211 (#1427).
    public var pictureProblem: String?
    /// What the author should fix that doesn't stop the panel: a click in the tree (or its `then`) whose verb the manifest's
    /// `capabilities` doesn't declare, a name there this Percolator doesn't know; nil when none. Added in 215 (#1478).
    public var warnings: [String]?
    /// The choices a check with a `choices` event printed, instead of a tree. Added in 238 (#1569).
    public var options: [PanelOption]?

    public init(
        tree: PanelTree? = nil, error: PanelRunError? = nil, stderr: String? = nil, milliseconds: Int? = nil, approval: PanelApproval? = nil,
        problem: PanelProblem? = nil, picture: Data? = nil, pictureProblem: String? = nil, warnings: [String]? = nil,
        options: [PanelOption]? = nil
    ) {
        self.tree = tree
        self.error = error
        self.stderr = stderr
        self.milliseconds = milliseconds
        self.approval = approval
        self.problem = problem
        self.picture = picture
        self.pictureProblem = pictureProblem
        self.warnings = warnings
        self.options = options
    }

    private enum CodingKeys: String, CodingKey { case tree, error, stderr, milliseconds, approval, problem, picture, pictureProblem, warnings, options }

    /// Tolerant: each field that doesn't decode reads nil.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tree = container.lossy(forKey: .tree)
        error = container.lossy(forKey: .error)
        stderr = container.lossy(forKey: .stderr)
        milliseconds = container.lossy(forKey: .milliseconds)
        approval = container.lossy(forKey: .approval)
        problem = container.lossy(forKey: .problem)
        picture = container.lossy(forKey: .picture)
        pictureProblem = container.lossy(forKey: .pictureProblem)
        warnings = container.lossy(forKey: .warnings)
        options = container.decodeLossyList(PanelOption.self, forKey: .options)
    }
}
