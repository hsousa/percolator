import Foundation

/// Which agent CLI runs an agent (`"claude"`, later `"codex"`). On the wire a bare string; an id this build doesn't
/// know still decodes (and shows as unavailable, `ProviderInfo.unknown`). As a dictionary key it encodes as a JSON
/// object key (`CodingKeyRepresentable`), never as an alternating key/value array. Added in 39.
public struct ProviderID: Hashable, Sendable, RawRepresentable, ExpressibleByStringLiteral, CustomStringConvertible, Comparable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        rawValue = value
    }

    public var description: String { rawValue }

    public static func < (lhs: ProviderID, rhs: ProviderID) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Claude Code.
    public static let claude: ProviderID = "claude"
    /// OpenAI Codex.
    public static let codex: ProviderID = "codex"
}

extension ProviderID: Codable {
    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

extension ProviderID: CodingKeyRepresentable {
    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public var codingKey: any CodingKey { Key(stringValue: rawValue) }

    public init?<T: CodingKey>(codingKey: T) {
        rawValue = codingKey.stringValue
    }
}

/// One permission mode a provider offers: the value sent to the daemon, its label, and whether it removes the
/// agent's guard rails (shown with a warning). Added in 39.
public struct ModeInfo: Codable, Hashable, Sendable {
    public var value: String
    public var label: String
    public var dangerous: Bool

    public init(value: String, label: String, dangerous: Bool = false) {
        self.value = value
        self.label = label
        self.dangerous = dangerous
    }

    private enum CodingKeys: String, CodingKey { case value, label, dangerous }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        value = try container.decode(String.self, forKey: .value)
        label = try container.decode(String.self, forKey: .label)
        dangerous = try container.decodeIfPresent(Bool.self, forKey: .dangerous) ?? false
    }
}

/// Why a provider can't run (`ProviderInfo.unavailableKind`). Added in 85 (#457). A kind this build doesn't know, or a
/// value that isn't a string, decodes as no kind (the client then words it generically).
public enum ProviderUnavailableKind: String, Codable, Hashable, Sendable, CaseIterable {
    /// The CLI isn't on the searched PATH and no configured binary path resolves (`ProviderInfo.searchedPath`).
    case notFound
    /// The login shell that supplies PATH failed (launch, exit, no environment); the fallback PATH has no CLI.
    case captureFailed
    /// The login shell took too long; the fallback PATH has no CLI.
    case captureTimedOut
    /// The binary resolves but can't be used (e.g. Codex without `app-server`, or an unreadable version).
    case incompatible
}

/// What the host knows about one provider: whether it can run, and what it supports (`Snapshot.providers`, the
/// `providers` event). Added in 39.
public struct ProviderInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: ProviderID
    public var displayName: String
    public var available: Bool
    /// Why `available` is false (shown to the person); nil when available.
    public var unavailableReason: String?
    /// What kind of failure `unavailableReason` describes; nil when available, unknown or from a daemon older than 85.
    public var unavailableKind: ProviderUnavailableKind?
    /// With `notFound`: the directories searched for the CLI, home abbreviated `~`, de-duplicated, the daemon's own shim
    /// directories left out. Nil otherwise or when malformed. Added in 85 (#457).
    public var searchedPath: [String]?
    /// The CLI's version, when known.
    public var version: String?
    public var permissionModes: [ModeInfo]
    public var effortLevels: [String]
    /// The agent's conversation can move to its own TUI in a terminal tab.
    public var terminalHandoff: Bool
    /// Model, effort and mode changes apply to a running agent.
    public var liveSettings: Bool
    public var backgroundTasks: Bool
    public var slashCommands: Bool
    public var askQuestion: Bool
    /// Turns report their cost.
    public var cost: Bool
    /// Its browser sign-in can ask for a code to be pasted.
    public var loginNeedsCode: Bool
    /// It reports rate-limit windows (`AccountUsage`).
    public var usageWindows: Bool
    /// Where the person sees their plan usage (opened by the usage popover's link); nil when the provider has none.
    /// A value that isn't an http(s) URL decodes as nil. Added to 39 before release, so no version bump.
    public var usageURL: URL?
    /// The name of the provider's mark in the client's image catalog (e.g. `claude`); nil when the provider names none
    /// (the client then draws a letter mark). A value that isn't a non-empty string decodes as nil. Added to 39 before
    /// release, so no version bump.
    public var icon: String?
    /// A conversation can be forked from a finished turn's reply (`session.fork`). Added in 50 (#147).
    public var fork: Bool

    public init(
        id: ProviderID, displayName: String, available: Bool, unavailableReason: String? = nil,
        unavailableKind: ProviderUnavailableKind? = nil, searchedPath: [String]? = nil, version: String? = nil,
        permissionModes: [ModeInfo] = [], effortLevels: [String] = [],
        terminalHandoff: Bool = false, liveSettings: Bool = false, backgroundTasks: Bool = false, slashCommands: Bool = false,
        askQuestion: Bool = false, cost: Bool = false, loginNeedsCode: Bool = false, usageWindows: Bool = false,
        usageURL: URL? = nil, icon: String? = nil, fork: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.available = available
        self.unavailableReason = unavailableReason
        self.unavailableKind = unavailableKind
        self.searchedPath = searchedPath
        self.version = version
        self.permissionModes = permissionModes
        self.effortLevels = effortLevels
        self.terminalHandoff = terminalHandoff
        self.liveSettings = liveSettings
        self.backgroundTasks = backgroundTasks
        self.slashCommands = slashCommands
        self.askQuestion = askQuestion
        self.cost = cost
        self.loginNeedsCode = loginNeedsCode
        self.usageWindows = usageWindows
        self.usageURL = usageURL
        self.icon = icon
        self.fork = fork
    }

    /// A provider id this host doesn't know: unavailable, offering nothing.
    public static func unknown(_ id: ProviderID) -> ProviderInfo {
        ProviderInfo(id: id, displayName: id.rawValue, available: false, unavailableReason: "Unknown provider")
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, available, unavailableReason, unavailableKind, searchedPath, version, permissionModes, effortLevels
        case terminalHandoff, liveSettings, backgroundTasks, slashCommands, askQuestion, cost, loginNeedsCode, usageWindows, usageURL, icon, fork
    }

    /// Tolerant: every field but `id` may be missing (a flag reads as off, a list as empty, the name as the id).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(ProviderID.self, forKey: .id)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? id.rawValue
        available = try container.decodeIfPresent(Bool.self, forKey: .available) ?? false
        unavailableReason = try container.decodeIfPresent(String.self, forKey: .unavailableReason)
        unavailableKind = (try? container.decodeIfPresent(String.self, forKey: .unavailableKind)).flatMap(ProviderUnavailableKind.init(rawValue:))
        searchedPath = try? container.decodeIfPresent([String].self, forKey: .searchedPath)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        permissionModes = try container.decodeIfPresent([ModeInfo].self, forKey: .permissionModes) ?? []
        effortLevels = try container.decodeIfPresent([String].self, forKey: .effortLevels) ?? []
        func flag(_ key: CodingKeys) throws -> Bool { try container.decodeIfPresent(Bool.self, forKey: key) ?? false }
        terminalHandoff = try flag(.terminalHandoff)
        liveSettings = try flag(.liveSettings)
        backgroundTasks = try flag(.backgroundTasks)
        slashCommands = try flag(.slashCommands)
        askQuestion = try flag(.askQuestion)
        cost = try flag(.cost)
        loginNeedsCode = try flag(.loginNeedsCode)
        usageWindows = try flag(.usageWindows)
        fork = try flag(.fork)
        // Lenient: a wrong type or a string that isn't an http(s) URL with a host is nil, never a failed decode.
        usageURL = (try? container.decodeIfPresent(String.self, forKey: .usageURL)).flatMap { text in
            guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host(), !host.isEmpty else { return nil }
            return url
        }
        icon = (try? container.decodeIfPresent(String.self, forKey: .icon)).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// The `modelCatalog` event's payload: one provider's models. Added in 39.
struct ProviderModels: Codable, Hashable, Sendable {
    var provider: ProviderID
    var models: [ModelInfo]

    var event: Event { .modelCatalogUpdated(provider: provider, models: models) }
}

/// The `slashCommands` event's payload: one provider's host-wide slash commands. Added in 39.
struct ProviderSlashCommands: Codable, Hashable, Sendable {
    var provider: ProviderID
    var names: [String]
    /// Absent from a daemon older than 53 and when empty.
    var details: [SlashCommandDetail]?

    var event: Event { .slashCommandsUpdated(provider: provider, names: names, details: details ?? []) }

    private enum CodingKeys: String, CodingKey { case provider, names, details }

    init(provider: ProviderID, names: [String], details: [SlashCommandDetail]? = nil) {
        self.provider = provider
        self.names = names
        self.details = details
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(provider, forKey: .provider)
        try container.encode(names, forKey: .names)
        try container.encodeIfPresent(details, forKey: .details)
    }
}
