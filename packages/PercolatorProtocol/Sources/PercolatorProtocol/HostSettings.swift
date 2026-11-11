import Foundation

/// The host-level settings a client edits with `host.setSetting` (Build queue, Session naming), as the daemon resolves
/// them from its global `config.json`. In `Snapshot.hostSettings` and the `host.settings` event. Pool budgets aren't here:
/// they come with the slots snapshot (`SlotPool.budget`). Added in 65 (#212).
public struct HostSettings: Codable, Hashable, Sendable {
    /// `sessions.autoName`, resolved (defaults applied).
    public struct AutoName: Codable, Hashable, Sendable {
        public var enabled: Bool
        /// Tried in order (`apple` = on device, `cheapest` = the provider's naming model, else a model id); never empty.
        public var model: [String]
        public var instructions: String?
        /// The `pattern` of each `sessions.autoName.references` entry, in order.
        public var references: [String]

        public init(enabled: Bool, model: [String], instructions: String? = nil, references: [String] = []) {
            self.enabled = enabled
            self.model = model
            self.instructions = instructions
            self.references = references
        }

        private enum CodingKeys: String, CodingKey { case enabled, model, instructions, references }

        /// Tolerant: missing fields take the daemon's defaults.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
            model = try container.decodeIfPresent([String].self, forKey: .model) ?? []
            instructions = try container.decodeIfPresent(String.self, forKey: .instructions)
            references = try container.decodeIfPresent([String].self, forKey: .references) ?? []
        }
    }

    public var autoName: AutoName
    /// `xcslot.shims`: the daemon puts its `xcodebuild`/`swift` queue shims first on agent and terminal PATH.
    public var xcslotShims: Bool
    /// Read-only: whether the user-level shims (`xcslot shims install`) are installed on the host; nil = unknown.
    public var userShimsInstalled: Bool?
    /// Read-only: whether the on-device model (`apple`) can answer now (Apple Intelligence on, model downloaded); nil = unknown.
    public var appleModelAvailable: Bool?
    /// Each provider's configured `<provider>.binaryPath` as written in the global config (only the set ones); nil from a
    /// daemon older than 85 or when malformed. Added in 85 (#457).
    public var binaryPaths: [ProviderID: String]?

    public init(
        autoName: AutoName, xcslotShims: Bool, userShimsInstalled: Bool? = nil, appleModelAvailable: Bool? = nil,
        binaryPaths: [ProviderID: String]? = nil
    ) {
        self.autoName = autoName
        self.xcslotShims = xcslotShims
        self.userShimsInstalled = userShimsInstalled
        self.appleModelAvailable = appleModelAvailable
        self.binaryPaths = binaryPaths
    }

    private enum CodingKeys: String, CodingKey { case autoName, xcslotShims, userShimsInstalled, appleModelAvailable, binaryPaths }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        autoName = try container.decodeIfPresent(AutoName.self, forKey: .autoName) ?? AutoName(enabled: true, model: [])
        xcslotShims = try container.decodeIfPresent(Bool.self, forKey: .xcslotShims) ?? true
        userShimsInstalled = try container.decodeIfPresent(Bool.self, forKey: .userShimsInstalled)
        appleModelAvailable = try container.decodeIfPresent(Bool.self, forKey: .appleModelAvailable)
        binaryPaths = try? container.decodeIfPresent([ProviderID: String].self, forKey: .binaryPaths)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(autoName, forKey: .autoName)
        try container.encode(xcslotShims, forKey: .xcslotShims)
        try container.encodeIfPresent(userShimsInstalled, forKey: .userShimsInstalled)
        try container.encodeIfPresent(appleModelAvailable, forKey: .appleModelAvailable)
        try container.encodeIfPresent(binaryPaths, forKey: .binaryPaths)
    }
}

/// A `host.setSetting` value. Wire: `{"bool": true}`, `{"int": 4}`, `{"string": "x"}`, `{"strings": ["a"]}`, `{"unset": true}`
/// (exactly one key). Added in 65 (#212).
public enum HostSettingValue: Codable, Hashable, Sendable {
    case bool(Bool)
    case int(Int)
    case string(String)
    case strings([String])
    /// Removes the key (the built-in default applies).
    case unset

    private enum CodingKeys: String, CodingKey, CaseIterable { case bool, int, string, strings, unset }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let present = CodingKeys.allCases.filter { container.contains($0) }
        guard present.count == 1, let key = present.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A host setting value has exactly one kind"))
        }
        switch key {
        case .bool: self = .bool(try container.decode(Bool.self, forKey: .bool))
        case .int: self = .int(try container.decode(Int.self, forKey: .int))
        case .string: self = .string(try container.decode(String.self, forKey: .string))
        case .strings: self = .strings(try container.decode([String].self, forKey: .strings))
        case .unset:
            guard try container.decode(Bool.self, forKey: .unset) else {
                throw DecodingError.dataCorruptedError(forKey: .unset, in: container, debugDescription: "unset must be true")
            }
            self = .unset
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .bool(let value): try container.encode(value, forKey: .bool)
        case .int(let value): try container.encode(value, forKey: .int)
        case .string(let value): try container.encode(value, forKey: .string)
        case .strings(let value): try container.encode(value, forKey: .strings)
        case .unset: try container.encode(true, forKey: .unset)
        }
    }
}

/// `host.setSetting` params: one allowlisted key (`HostSettingKey`) and its value. Added in 65 (#212).
public struct HostSettingParams: Codable, Hashable, Sendable {
    public var key: String
    public var value: HostSettingValue

    public init(key: String, value: HostSettingValue) {
        self.key = key
        self.value = value
    }
}

/// The keys `host.setSetting` accepts; anything else is `invalidRequest`. Shared so clients name keys the daemon's way.
public enum HostSettingKey {
    public static let autoNameEnabled = "sessions.autoName.enabled"
    public static let autoNameModel = "sessions.autoName.model"
    public static let autoNameInstructions = "sessions.autoName.instructions"
    public static let autoNameReferences = "sessions.autoName.references"
    public static let xcslotShims = "xcslot.shims"
    /// `<provider>.binaryPath` (`claude.binaryPath`, `codex.binaryPath`): a string (absolute or `~`) or unset. Added in 85 (#457).
    public static func binaryPath(_ provider: ProviderID) -> String { "\(provider.rawValue).binaryPath" }
    /// The providers whose binary path `host.setSetting` edits (a new provider with a `binaryPath` config key joins here).
    public static let binaryPathProviders: [ProviderID] = [.claude, .codex]
    /// `xcslot.pool.<name>.budget`.
    public static func poolBudget(_ pool: String) -> String { "xcslot.pool.\(pool).budget" }
    /// The pool a `xcslot.pool.<name>.budget` key names (unvalidated), else nil.
    public static func pool(fromBudgetKey key: String) -> String? {
        let prefix = "xcslot.pool.", suffix = ".budget"
        guard key.hasPrefix(prefix), key.hasSuffix(suffix), key.count > prefix.count + suffix.count else { return nil }
        return String(key.dropFirst(prefix.count).dropLast(suffix.count))
    }
}
