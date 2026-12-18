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
    /// The manifest's declared props with their defaults, what an opener asks for before `panel.open`; nil when it
    /// declares none. Added in 211 (#1428).
    public var props: [String: JSONValue]?

    public init(
        name: String, title: String? = nil, symbol: String? = nil, source: Source?, folder: String, error: String? = nil,
        needsApproval: Bool = false, props: [String: JSONValue]? = nil
    ) {
        self.name = name
        self.title = title
        self.symbol = symbol
        self.source = source
        self.folder = folder
        self.error = error
        self.needsApproval = needsApproval
        self.props = props
    }

    private enum CodingKeys: String, CodingKey { case name, title, symbol, source, folder, error, needsApproval, props }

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

    public init(
        tree: PanelTree? = nil, error: PanelRunError? = nil, stderr: String? = nil, milliseconds: Int? = nil, approval: PanelApproval? = nil,
        problem: PanelProblem? = nil, picture: Data? = nil, pictureProblem: String? = nil
    ) {
        self.tree = tree
        self.error = error
        self.stderr = stderr
        self.milliseconds = milliseconds
        self.approval = approval
        self.problem = problem
        self.picture = picture
        self.pictureProblem = pictureProblem
    }

    private enum CodingKeys: String, CodingKey { case tree, error, stderr, milliseconds, approval, problem, picture, pictureProblem }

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
    }
}
