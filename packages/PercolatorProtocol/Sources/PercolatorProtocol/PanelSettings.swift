import Foundation

/// What one config file sets for one panel, its `panels.<name>` (ADR 0058): the hidden-refresh mode, the interval in seconds
/// and the props' values. The same shape in the global config, `.percolator.json` and `.percolator.local.json`. Lossy: a
/// member of the wrong type reads as unset, as does a prop no JSON answer can carry (JSON5's `Infinity` and `NaN`). Added in 228 (#1565).
public struct PanelSettings: Codable, Hashable, Sendable {
    public var refresh: PanelRefreshMode?
    public var every: Int?
    /// As saved: one that doesn't fit its prop is ignored where it is read (`PanelProp.value(nearest:)`).
    public var props: [String: JSONValue]?

    public init(refresh: PanelRefreshMode? = nil, every: Int? = nil, props: [String: JSONValue]? = nil) {
        self.refresh = refresh
        self.every = every
        self.props = props
    }

    private enum CodingKeys: String, CodingKey { case refresh, every, props }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        refresh = (try? container.decodeIfPresent(PanelRefreshMode.self, forKey: .refresh)) ?? nil
        every = (try? container.decodeIfPresent(Int.self, forKey: .every)) ?? nil
        props = ((try? container.decodeIfPresent([String: JSONValue].self, forKey: .props)) ?? nil)?.filter { $0.value.isEncodable }
    }

    public var isEmpty: Bool { refresh == nil && every == nil && (props ?? [:]).isEmpty }

    /// Member by member and prop by prop: what `overlay` sets wins.
    public func merging(_ overlay: PanelSettings) -> PanelSettings {
        let merged = (props ?? [:]).merging(overlay.props ?? [:]) { _, new in new }
        return PanelSettings(refresh: overlay.refresh ?? refresh, every: overlay.every ?? every, props: merged.isEmpty ? nil : merged)
    }

    /// A map whose bad entries (not a table) are dropped alone.
    struct LossyEntry: Decodable {
        var value: PanelSettings?
        init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode(PanelSettings.self) }
    }

    /// `[name: PanelSettings]` without the entries that aren't tables or set nothing.
    static func lossyMap<Key: CodingKey>(_ container: KeyedDecodingContainer<Key>, forKey key: Key) -> [String: PanelSettings]? {
        guard let raw = try? container.decodeIfPresent([String: LossyEntry].self, forKey: key) else { return nil }
        let kept = raw.compactMapValues(\.value).filter { !$0.value.isEmpty }
        return kept.isEmpty ? nil : kept
    }
}

/// One panel's settings in a project's own two layers (ADR 0058). `userApplied`/`sharedApplied` are about the props alone:
/// false while that file's values wait for the person's approval (then the next layer's apply); the refresh mode and
/// interval always apply. Added in 228 (#1565).
public struct PanelSettingLayers: Codable, Hashable, Sendable {
    public var user: PanelSettings?
    public var userApplied: Bool
    public var shared: PanelSettings?
    public var sharedApplied: Bool

    public init(user: PanelSettings? = nil, userApplied: Bool = true, shared: PanelSettings? = nil, sharedApplied: Bool = true) {
        self.user = user
        self.userApplied = userApplied
        self.shared = shared
        self.sharedApplied = sharedApplied
    }

    private enum CodingKeys: String, CodingKey { case user, userApplied, shared, sharedApplied }

    /// A malformed flag reads as not applied: a value is never shown as in force by mistake.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        user = (try? container.decodeIfPresent(PanelSettings.self, forKey: .user)) ?? nil
        shared = (try? container.decodeIfPresent(PanelSettings.self, forKey: .shared)) ?? nil
        userApplied = container.contains(.userApplied) ? (try? container.decode(Bool.self, forKey: .userApplied)) ?? false : true
        sharedApplied = container.contains(.sharedApplied) ? (try? container.decode(Bool.self, forKey: .sharedApplied)) ?? false : true
    }

    public var isEmpty: Bool { user?.isEmpty != false && shared?.isEmpty != false }

    /// THE order of a project's layers, nearest first: the person's, then the shared one, each without the props that wait
    /// for approval.
    public var inForce: [PanelSettings] {
        func applied(_ settings: PanelSettings?, _ honoured: Bool) -> PanelSettings? {
            guard var settings else { return nil }
            if !honoured { settings.props = nil }
            return settings
        }
        return [applied(user, userApplied), applied(shared, sharedApplied)].compactMap(\.self)
    }
}

/// Which of a panel's settings `project.setPanelSetting` changes. On the wire `"refresh"`, `"every"` or `"props.<name>"`.
public enum PanelSettingField: Hashable, Sendable, Codable {
    case refresh, every
    case prop(String)

    private static let propPrefix = "props."

    public var rawValue: String {
        switch self {
        case .refresh: "refresh"
        case .every: "every"
        case .prop(let name): Self.propPrefix + name
        }
    }

    public init?(rawValue: String) {
        switch rawValue {
        case "refresh": self = .refresh
        case "every": self = .every
        default:
            guard rawValue.hasPrefix(Self.propPrefix), rawValue.count > Self.propPrefix.count else { return nil }
            self = .prop(String(rawValue.dropFirst(Self.propPrefix.count)))
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let field = Self(rawValue: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "\(text) isn't a panel setting")
        }
        self = field
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// `project.setPanelSetting`: change one setting of one panel in the project's User and/or Shared file (ADR 0058). A nil side
/// is left alone; `.unset` removes the value there. `refresh` takes a `.string` mode, `every` an `.int` of seconds, a prop
/// `.json`. Person only; answered with the updated `Project`. Added in 228 (#1565).
public struct SetPanelSettingParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var panel: String
    public var field: PanelSettingField
    public var user: HostSettingValue?
    public var shared: HostSettingValue?

    public init(projectID: ProjectID, panel: String, field: PanelSettingField, user: HostSettingValue? = nil, shared: HostSettingValue? = nil) {
        self.projectID = projectID
        self.panel = panel
        self.field = field
        self.user = user
        self.shared = shared
    }
}
