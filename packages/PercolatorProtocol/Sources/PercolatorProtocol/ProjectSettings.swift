import Foundation

/// A project setting that lives in the layered config files (`.percolator.json` Shared, `.percolator.local.json` User).
/// The raw value is the dotted config key. Added in 49 (#248).
public enum ProjectSettingKey: String, Codable, Sendable, CaseIterable, Hashable {
    case tint = "appearance.tint"
    case icon = "appearance.icon"
    case model = "agent.model"
    case effort = "agent.effort"
    case permissionMode = "agent.permissionMode"
}

extension ProjectSettingKey: CodingKeyRepresentable {
    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public var codingKey: any CodingKey { Key(stringValue: rawValue) }

    public init?<T: CodingKey>(codingKey: T) {
        self.init(rawValue: codingKey.stringValue)
    }
}

/// A project's icon: an SF Symbol name or an image path relative to the repo root. JSON `{"symbol": …}` or
/// `{"image": …}`; exactly one key.
public enum ProjectIcon: Codable, Hashable, Sendable {
    case symbol(String)
    case image(String)

    private enum CodingKeys: String, CodingKey { case symbol, image }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let symbol = try container.decodeIfPresent(String.self, forKey: .symbol)
        let image = try container.decodeIfPresent(String.self, forKey: .image)
        switch (symbol, image) {
        case (let symbol?, nil): self = .symbol(symbol)
        case (nil, let image?): self = .image(image)
        default:
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "an icon has exactly one of symbol or image"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .symbol(let name): try container.encode(name, forKey: .symbol)
        case .image(let path): try container.encode(path, forKey: .image)
        }
    }
}

/// One setting's value: a string, or the icon object. JSON: a string, or `{"symbol"|"image": …}`.
public enum ProjectSettingValue: Codable, Hashable, Sendable {
    case string(String)
    case icon(ProjectIcon)

    public var stringValue: String? {
        if case .string(let value) = self { value } else { nil }
    }

    public var iconValue: ProjectIcon? {
        if case .icon(let value) = self { value } else { nil }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            self = .string(string)
        } else {
            self = .icon(try container.decode(ProjectIcon.self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .icon(let value): try container.encode(value)
        }
    }
}

/// A write to one layer of one setting. JSON `{"set": value}` or `{"remove": true}`.
public enum SettingChange: Codable, Hashable, Sendable {
    case set(ProjectSettingValue)
    case remove

    private enum CodingKeys: String, CodingKey { case set, remove }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let value = try container.decodeIfPresent(ProjectSettingValue.self, forKey: .set)
        let remove = try container.decodeIfPresent(Bool.self, forKey: .remove) ?? false
        switch (value, remove) {
        case (let value?, false): self = .set(value)
        case (nil, true): self = .remove
        default:
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "a change is exactly one of set or remove"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .set(let value): try container.encode(value, forKey: .set)
        case .remove: try container.encode(true, forKey: .remove)
        }
    }
}

/// One setting across the layers. `inherited` is the global config (tint: including the built-in crimson); nil means
/// the CLI's own default.
public struct ProjectSettingEntry: Codable, Hashable, Sendable {
    public var user: ProjectSettingValue?
    /// False only when `user` comes from a git-tracked `.percolator.local.json` and the daemon stripped it (a gated key
    /// in a repo that isn't trusted). Always encoded; absent decodes as true.
    public var userApplied: Bool
    public var shared: ProjectSettingValue?
    /// False only when `shared` is set but the daemon stripped it because the repo isn't trusted.
    public var sharedApplied: Bool
    public var inherited: ProjectSettingValue?

    public init(
        user: ProjectSettingValue? = nil, userApplied: Bool = true, shared: ProjectSettingValue? = nil,
        sharedApplied: Bool = true, inherited: ProjectSettingValue? = nil
    ) {
        self.user = user
        self.userApplied = userApplied
        self.shared = shared
        self.sharedApplied = sharedApplied
        self.inherited = inherited
    }

    /// The repo layers only: applied user, else applied shared.
    public var layered: ProjectSettingValue? { (userApplied ? user : nil) ?? (sharedApplied ? shared : nil) }

    public var effective: ProjectSettingValue? { layered ?? inherited }

    private enum CodingKeys: String, CodingKey { case user, userApplied, shared, sharedApplied, inherited }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        user = try container.decodeIfPresent(ProjectSettingValue.self, forKey: .user)
        userApplied = try container.decodeIfPresent(Bool.self, forKey: .userApplied) ?? true
        shared = try container.decodeIfPresent(ProjectSettingValue.self, forKey: .shared)
        sharedApplied = try container.decodeIfPresent(Bool.self, forKey: .sharedApplied) ?? true
        inherited = try container.decodeIfPresent(ProjectSettingValue.self, forKey: .inherited)
    }
}

/// A project's settings across layers, daemon-computed and never persisted. Added in 49 (#248).
public struct ProjectSettings: Codable, Hashable, Sendable {
    public var entries: [ProjectSettingKey: ProjectSettingEntry]
    /// The project is a git repo, so a Shared (`.percolator.json`) layer exists.
    public var sharedAvailable: Bool
    /// `.percolator.local.json` is tracked by git (so User writes would be committed).
    public var localFileTracked: Bool

    public init(entries: [ProjectSettingKey: ProjectSettingEntry] = [:], sharedAvailable: Bool = false, localFileTracked: Bool = false) {
        self.entries = entries
        self.sharedAvailable = sharedAvailable
        self.localFileTracked = localFileTracked
    }

    /// A missing key reads as all nil with `userApplied` and `sharedApplied` true.
    public subscript(key: ProjectSettingKey) -> ProjectSettingEntry { entries[key] ?? ProjectSettingEntry() }

    /// Effective agent defaults from the repo layers (applied user, else applied shared), without inherited global values.
    public var agentDefaults: AgentSettings {
        AgentSettings(
            model: self[.model].layered?.stringValue, effort: self[.effort].layered?.stringValue,
            permissionMode: self[.permissionMode].layered?.stringValue)
    }

    public var effectiveTint: String? { self[.tint].effective?.stringValue }

    private enum CodingKeys: String, CodingKey { case entries, sharedAvailable, localFileTracked }

    private struct EntryKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    /// Tolerant: an entry keyed by a setting this peer doesn't know is skipped whatever its shape; a known key with a
    /// bad shape still fails.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var entries: [ProjectSettingKey: ProjectSettingEntry] = [:]
        if container.contains(.entries), try !container.decodeNil(forKey: .entries) {
            let raw = try container.nestedContainer(keyedBy: EntryKey.self, forKey: .entries)
            for name in raw.allKeys {
                guard let key = ProjectSettingKey(rawValue: name.stringValue) else { continue }
                entries[key] = try raw.decode(ProjectSettingEntry.self, forKey: name)
            }
        }
        self.entries = entries
        sharedAvailable = try container.decodeIfPresent(Bool.self, forKey: .sharedAvailable) ?? false
        localFileTracked = try container.decodeIfPresent(Bool.self, forKey: .localFileTracked) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Dictionary(uniqueKeysWithValues: entries.map { ($0.key.rawValue, $0.value) }), forKey: .entries)
        try container.encode(sharedAvailable, forKey: .sharedAvailable)
        try container.encode(localFileTracked, forKey: .localFileTracked)
    }
}

/// The User layer when it can't live in `.percolator.local.json` (a non-git project, or a migration whose write
/// failed). Persisted in `project.json`. Added in 49 (#248).
public struct ProjectUserSettings: Codable, Hashable, Sendable {
    public var tint: String?
    public var icon: ProjectIcon?
    public var model: String?
    public var effort: String?
    public var permissionMode: String?

    public init(tint: String? = nil, icon: ProjectIcon? = nil, model: String? = nil, effort: String? = nil, permissionMode: String? = nil) {
        self.tint = tint
        self.icon = icon
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
    }

    /// Setting a value of the wrong kind for the key (an icon for `tint`, a string for `icon`) is ignored.
    public subscript(key: ProjectSettingKey) -> ProjectSettingValue? {
        get {
            switch key {
            case .tint: tint.map { .string($0) }
            case .icon: icon.map { .icon($0) }
            case .model: model.map { .string($0) }
            case .effort: effort.map { .string($0) }
            case .permissionMode: permissionMode.map { .string($0) }
            }
        }
        set {
            if key == .icon {
                if newValue == nil { icon = nil } else if let value = newValue?.iconValue { icon = value }
                return
            }
            if newValue != nil, newValue?.stringValue == nil { return }
            let string = newValue?.stringValue
            switch key {
            case .tint: tint = string
            case .model: model = string
            case .effort: effort = string
            case .permissionMode: permissionMode = string
            case .icon: break
            }
        }
    }

    public var isEmpty: Bool { tint == nil && icon == nil && model == nil && effort == nil && permissionMode == nil }
}

/// `project.updateSetting`: change one setting in the User and/or Shared layer. A nil side is left alone. Answered
/// with the updated `Project`. Added in 49 (#248).
public struct UpdateProjectSettingParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var key: ProjectSettingKey
    public var user: SettingChange?
    public var shared: SettingChange?

    public init(projectID: ProjectID, key: ProjectSettingKey, user: SettingChange? = nil, shared: SettingChange? = nil) {
        self.projectID = projectID
        self.key = key
        self.user = user
        self.shared = shared
    }
}
