import Foundation

/// A project setting that lives in the layered config files (`.percolator.json` Shared, `.percolator.local.json` User).
/// The raw value is the dotted config key. Added in 49 (#248).
public enum ProjectSettingKey: String, Codable, Sendable, CaseIterable, Hashable {
    case tint = "appearance.tint"
    case icon = "appearance.icon"
    case model = "agent.model"
    case effort = "agent.effort"
    case permissionMode = "agent.permissionMode"
    /// An `ImageSizePreset` raw value: the project's size for attached images, over each client's own. Added in 82 (#271).
    case imageSize = "attachments.imageSize"
    /// The worktree pool (#748, ADR 0015), git projects only, never in `ProjectUserSettings`: a `.bool`, `.int`s and a
    /// `.strings` list of ignored-file globs. Added in 103 (#750).
    case reuseWorktrees = "worktrees.reuse.enabled"
    case poolMaxFree = "worktrees.reuse.maxFree"
    case poolIdleDays = "worktrees.reuse.idleDays"
    case poolWipe = "worktrees.reuse.wipe"
    /// A `DefaultWorkspace` raw value: what New Session's "Project default" makes. Git projects only (outside git a
    /// session always uses the folder), never in `ProjectUserSettings`. Added in 116 (#874).
    case defaultWorkspace = "sessions.defaultWorkspace"
    /// `.int`: context tokens at which a turn's end queues a compaction, 0 = off, else `AutoCompactRules.range`. Git projects
    /// only, never in `ProjectUserSettings`. Added in 121 (#911).
    case autoCompactAfter = "agent.autoCompactAfter"
    /// `.bool`: compact an idle conversation before its prompt cache expires. Git projects only. Added in 121 (#911).
    case idleCompaction = "agent.idleCompaction"
    /// `.bool`: queue one continue prompt when a usage limit with a known reset time passes. Git projects only. Added in 125 (#912).
    case autoResumeOnLimit = "agent.autoResumeOnLimit"
    /// Worktree setup and teardown (#1375, ADR 0047), git projects only: `.string` commands (trusted-only), a `.bool`
    /// wait, and `.strings` lists of root-relative paths. Added in 195.
    case setupCommand = "worktrees.setup.command"
    case setupWait = "worktrees.setup.wait"
    case setupCopy = "worktrees.setup.copy"
    case setupLink = "worktrees.setup.link"
    case teardownCommand = "worktrees.teardown.command"
    /// The merge queue's commands (ADR 0061, #1591), git projects only: what must pass before a push, and what runs after a
    /// landing. `.string`, trusted-only. Added in 235.
    case mergeQueueVerify = "mergeQueue.verify"
    case mergeQueueLanded = "mergeQueue.landed"
    /// `.bool`: after a landing Percolator brings the project folder up to the target branch when that is safe (ADR 0063). Not
    /// trusted-only. Added in 237 (#1605).
    case mergeQueueUpdatesFolder = "mergeQueue.updateProjectFolder"
    /// How finished work lands (a `LandingMethod`) and when (a `LandingMoment`), git projects only, `.string`, trusted-only in
    /// the person's file (ADR 0065). Added in 239 (#1598).
    case landingMethod = "landing.method"
    case landingWhen = "landing.when"
    /// `.bool`: the project's simulators are silent while a test run holds them. Git projects only (only their sessions have
    /// simulators of their own). Added in 243 (#1612).
    case muteSimulatorsDuringTests = "simulators.muteDuringTests"
    /// `.string`: what New Session on an issue starts with (`IssuePrompt`). Not trusted-only: it fills a field the person
    /// reads before sending. Git projects only. Added in 248 (#1617).
    case issuePrompt = "sessions.issuePrompt"
    /// `ProjectSettingValue.disposableRules`: what the daemon may prune in the project's checkouts (ADR 0017). Git projects only
    /// (only ignored files go). Not trusted-only. Added in 270 (#1730).
    case disposable = "disk.disposable"

    /// The worktree pool's keys (#750).
    public var isWorktreePoolKey: Bool {
        switch self {
        case .reuseWorktrees, .poolMaxFree, .poolIdleDays, .poolWipe: true
        default: false
        }
    }

    /// The worktree setup and teardown keys (#1375).
    public var isWorktreeSetupKey: Bool {
        switch self {
        case .setupCommand, .setupWait, .setupCopy, .setupLink, .teardownCommand: true
        default: false
        }
    }

    /// The keys whose values run as shell commands: trust-gated in the repo layers (#1375).
    public var isCommand: Bool { self == .setupCommand || self == .teardownCommand || isMergeQueueCommand }

    /// The merge queue's commands (#1591).
    public var isMergeQueueCommand: Bool { self == .mergeQueueVerify || self == .mergeQueueLanded }

    /// How and when work lands (#1598, ADR 0065): the person's to choose, never an agent's.
    public var isLandingChoice: Bool { self == .landingMethod || self == .landingWhen }

    /// Everything about how work lands: a repository file's value counts as the target branch has it, not as the folder does
    /// (ADR 0063).
    public var isLandingKey: Bool { isMergeQueueCommand || self == .mergeQueueUpdatesFolder || isLandingChoice }

    /// Keys that exist only in git projects: the pool's, the setup's, the landing ones, `defaultWorkspace`, the compaction pair and
    /// `autoResumeOnLimit`, `muteSimulatorsDuringTests`, `issuePrompt`, `disposable`. Never in `ProjectUserSettings`.
    public var isGitOnly: Bool {
        isWorktreePoolKey || isWorktreeSetupKey || isLandingKey || self == .defaultWorkspace || self == .autoCompactAfter || self == .idleCompaction
            || self == .autoResumeOnLimit || self == .muteSimulatorsDuringTests || self == .issuePrompt || self == .disposable
    }
}

/// `agent.autoCompactAfter`'s bounds (#911), shared by the daemon's validation and the clients' pickers.
public enum AutoCompactRules {
    /// A non-zero threshold lies in this range (context tokens); 0 turns threshold compaction off.
    public static let range = 100_000...1_000_000
    /// The built-in threshold when no layer sets one.
    public static let builtInDefault = 400_000
    public static func isValid(_ tokens: Int) -> Bool { tokens == 0 || range.contains(tokens) }
}

/// `sessions.defaultWorkspace`'s values (#874): a new worktree (built-in) or the project folder. Also the daemon's
/// config type, so what `project.updateSetting` accepts is exactly what the config file decodes.
public enum DefaultWorkspace: String, Codable, Sendable, CaseIterable, Hashable {
    case worktree, root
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

/// A project's icon: an SF Symbol name, one emoji (`EmojiRule`; added in 247, #1583) or an image path relative to the repo
/// root. JSON `{"symbol": …}`, `{"emoji": …}` or `{"image": …}`; exactly one key. Any other shape (e.g. the withdrawn `{"automatic": true}`) fails to decode; the
/// containers that hold an icon (`ProjectSettingEntry`, `ProjectUserSettings`) read that as no icon.
public enum ProjectIcon: Codable, Hashable, Sendable {
    case symbol(String)
    case emoji(String)
    case image(String)

    private enum CodingKeys: String, CodingKey { case symbol, emoji, image }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let symbol = try container.decodeIfPresent(String.self, forKey: .symbol)
        let image = try container.decodeIfPresent(String.self, forKey: .image)
        let emoji = try container.decodeIfPresent(String.self, forKey: .emoji)
        switch (symbol, emoji, image) {
        case (let symbol?, nil, nil): self = .symbol(symbol)
        case (nil, let emoji?, nil): self = .emoji(emoji)
        case (nil, nil, let image?): self = .image(image)
        default:
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "an icon has exactly one of symbol, emoji or image"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .symbol(let name): try container.encode(name, forKey: .symbol)
        case .emoji(let emoji): try container.encode(emoji, forKey: .emoji)
        case .image(let path): try container.encode(path, forKey: .image)
        }
    }
}

/// What the daemon resolved `appearance.icon` to for display. Added in 52 (#133).
public enum ResolvedProjectIcon: Codable, Hashable, Sendable {
    case symbol(String)
    /// Added in 247 (#1583); an older app shows its default icon.
    case emoji(String)
    case image(path: String, token: String)

    private enum CodingKeys: String, CodingKey { case symbol, emoji, image, token }

    /// JSON `{"symbol": name}`, `{"emoji": character}` or `{"image": path, "token": t}`. Anything else throws (`ProjectSettings` then reads nil).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let symbol = try container.decodeIfPresent(String.self, forKey: .symbol) {
            self = .symbol(symbol)
        } else if let emoji = try container.decodeIfPresent(String.self, forKey: .emoji) {
            self = .emoji(emoji)
        } else if let path = try container.decodeIfPresent(String.self, forKey: .image) {
            self = .image(path: path, token: try container.decode(String.self, forKey: .token))
        } else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "unknown resolved icon kind"))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .symbol(let name): try container.encode(name, forKey: .symbol)
        case .emoji(let emoji): try container.encode(emoji, forKey: .emoji)
        case .image(let path, let token):
            try container.encode(path, forKey: .image)
            try container.encode(token, forKey: .token)
        }
    }
}

/// What kind of place a candidate icon was found in. Unknown raw values from a newer daemon decode to `.file`.
public enum IconCandidateKind: String, Codable, Hashable, Sendable {
    case xcodeAppIcon, iconComposer, android, web, file

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .file
    }
}

/// One image the daemon found in a project that could be its icon. `path` is repo-relative (an Icon Composer bundle's
/// path ends in `.icon`); `token` changes when the file does. Added in 52 (#133).
public struct IconCandidate: Codable, Hashable, Sendable {
    public var path: String
    public var kind: IconCandidateKind
    public var token: String
    public init(path: String, kind: IconCandidateKind, token: String) {
        self.path = path
        self.kind = kind
        self.token = token
    }
}

/// `project.iconCandidates`. Added in 52 (#133).
public struct ProjectIconCandidatesParams: Codable, Hashable, Sendable {
    public var projectID: QualifiedID<ProjectTag>
    public init(projectID: QualifiedID<ProjectTag>) { self.projectID = projectID }
}

/// `project.iconCandidates`' answer, ranked, at most 24. Added in 52 (#133).
public struct ProjectIconCandidates: Codable, Hashable, Sendable {
    public var candidates: [IconCandidate]
    public init(candidates: [IconCandidate]) { self.candidates = candidates }
}

/// `project.iconImage`. `path` (repo-relative, a candidate's) asks for that file instead of the resolved icon. `pixels`
/// asks for a daemon-rendered thumbnail at most that many pixels square (clamped up to 64, 128 or 256; nil or 0 = the
/// original bytes). Added in 52 (#133).
public struct ProjectIconImageParams: Codable, Hashable, Sendable {
    public var projectID: QualifiedID<ProjectTag>
    public var path: String?
    public var pixels: Int?
    public init(projectID: QualifiedID<ProjectTag>, path: String? = nil, pixels: Int? = nil) {
        self.projectID = projectID
        self.path = path
        self.pixels = pixels
    }

    private enum CodingKeys: String, CodingKey { case projectID, path, pixels }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectID = try container.decode(QualifiedID<ProjectTag>.self, forKey: .projectID)
        path = try container.decodeIfPresent(String.self, forKey: .path)
        pixels = try container.decodeIfPresent(Int.self, forKey: .pixels)
    }
}

/// `project.iconImage`'s answer. Added in 52 (#133).
public struct ProjectIconImage: Codable, Hashable, Sendable {
    public var data: Data
    public var type: String
    public var token: String
    public init(data: Data, type: String, token: String) {
        self.data = data
        self.type = type
        self.token = token
    }
}

/// `project.importIcon`. With `sourcePath` (repo-relative, e.g. an Icon Composer bundle) the daemon renders that file
/// and `data` is ignored (may be empty). Added in 52 (#133).
public struct ImportProjectIconParams: Codable, Hashable, Sendable {
    public var projectID: QualifiedID<ProjectTag>
    public var data: Data
    public var ext: String
    public var sourcePath: String?
    public init(projectID: QualifiedID<ProjectTag>, data: Data, ext: String, sourcePath: String? = nil) {
        self.projectID = projectID
        self.data = data
        self.ext = ext
        self.sourcePath = sourcePath
    }

    private enum CodingKeys: String, CodingKey { case projectID, data, ext, sourcePath }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectID = try container.decode(QualifiedID<ProjectTag>.self, forKey: .projectID)
        data = try container.decode(Data.self, forKey: .data)
        ext = try container.decode(String.self, forKey: .ext)
        sourcePath = try container.decodeIfPresent(String.self, forKey: .sourcePath)
    }
}

/// `project.importIcon`'s answer. Added in 52 (#133).
public struct ImportProjectIconResult: Codable, Hashable, Sendable {
    public var path: String
    public init(path: String) { self.path = path }
}

/// One setting's value. JSON: a string, a bool, an integer, a list of strings (bool/int/strings added in 103, #750), a
/// non-empty list of `disk.disposable` rules (270, #1730), or the icon `{"symbol"|"emoji"|"image": …}`.
public enum ProjectSettingValue: Codable, Hashable, Sendable {
    case string(String)
    case icon(ProjectIcon)
    case bool(Bool)
    case int(Int)
    case strings([String])
    /// Made only by `disposableRules(_:)`: an empty list is `.strings([])`, as `[]` decodes.
    case rules([DisposableRule])

    /// A `disk.disposable` list.
    public static func disposableRules(_ rules: [DisposableRule]) -> Self { rules.isEmpty ? .strings([]) : .rules(rules) }

    public var stringValue: String? {
        if case .string(let value) = self { value } else { nil }
    }

    public var iconValue: ProjectIcon? {
        if case .icon(let value) = self { value } else { nil }
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }

    public var intValue: Int? {
        if case .int(let value) = self { value } else { nil }
    }

    public var stringsValue: [String]? {
        if case .strings(let value) = self { value } else { nil }
    }

    public var rulesValue: [DisposableRule]? {
        switch self {
        case .rules(let value): value
        case .strings([]): []
        default: nil
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int.self) {
            self = .int(int)
        } else if let strings = try? container.decode([String].self) {
            self = .strings(strings)
        } else if let rules = try? container.decode([DisposableRule].self) {
            self = .rules(rules)
        } else {
            self = .icon(try container.decode(ProjectIcon.self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .icon(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .strings(let value): try container.encode(value)
        case .rules(let value): try container.encode(value)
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

    /// Tolerant per layer: a value shape this peer doesn't know (the withdrawn `{"automatic": true}` icon) reads as unset.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        user = (try? container.decodeIfPresent(ProjectSettingValue.self, forKey: .user)) ?? nil
        userApplied = try container.decodeIfPresent(Bool.self, forKey: .userApplied) ?? true
        shared = (try? container.decodeIfPresent(ProjectSettingValue.self, forKey: .shared)) ?? nil
        sharedApplied = try container.decodeIfPresent(Bool.self, forKey: .sharedApplied) ?? true
        inherited = (try? container.decodeIfPresent(ProjectSettingValue.self, forKey: .inherited)) ?? nil
    }
}

/// A project's settings across layers, daemon-computed and never persisted. Added in 49 (#248).
public struct ProjectSettings: Codable, Hashable, Sendable {
    public var entries: [ProjectSettingKey: ProjectSettingEntry]
    /// The project is a git repo, so a Shared (`.percolator.json`) layer exists.
    public var sharedAvailable: Bool
    /// `.percolator.local.json` is tracked by git (so User writes would be committed).
    public var localFileTracked: Bool
    /// The icon the daemon resolved for display (nil: none yet, or an older daemon). Added in 52 (#133).
    public var resolvedIcon: ResolvedProjectIcon?
    /// What the project's own files set for panels, by panel name (ADR 0058), only the panels one sets something for. A name
    /// means the panel in force in the project. Nil from an older daemon or when none is set; lossy. Added in 228 (#1565).
    public var panels: [String: PanelSettingLayers]?
    /// The project's own files (or its User record) set something besides its look (`appearance`), withheld values included
    /// (#1383). Nil from an older daemon. Added in 272.
    public var isConfigured: Bool?

    public init(
        entries: [ProjectSettingKey: ProjectSettingEntry] = [:], sharedAvailable: Bool = false, localFileTracked: Bool = false,
        resolvedIcon: ResolvedProjectIcon? = nil, panels: [String: PanelSettingLayers]? = nil,
        isConfigured: Bool? = nil
    ) {
        self.isConfigured = isConfigured
        self.panels = panels
        self.entries = entries
        self.sharedAvailable = sharedAvailable
        self.localFileTracked = localFileTracked
        self.resolvedIcon = resolvedIcon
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

    /// The project's image size override (#271); nil when unset or not a preset name.
    public var imageSize: ImageSizePreset? { ImageSizePreset(setting: self[.imageSize].effective?.stringValue) }

    /// What New Session's "Project default" makes (#874); nil when unset (an older daemon, a non-git project) or unknown.
    public var defaultWorkspace: DefaultWorkspace? {
        self[.defaultWorkspace].effective?.stringValue.flatMap(DefaultWorkspace.init(rawValue:))
    }

    private enum CodingKeys: String, CodingKey { case entries, sharedAvailable, localFileTracked, resolvedIcon, panels, isConfigured }

    /// A `panels` entry that may not be an object (nil then).
    private struct LossyPanel: Decodable {
        var value: PanelSettingLayers?
        init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode(PanelSettingLayers.self) }
    }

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
        // Tolerant: a kind a newer daemon added reads as no icon rather than failing the whole settings value.
        resolvedIcon = try? container.decodeIfPresent(ResolvedProjectIcon.self, forKey: .resolvedIcon)
        panels = (try? container.decodeIfPresent([String: LossyPanel].self, forKey: .panels))?.compactMapValues(\.value)
        isConfigured = (try? container.decodeIfPresent(Bool.self, forKey: .isConfigured)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Dictionary(uniqueKeysWithValues: entries.map { ($0.key.rawValue, $0.value) }), forKey: .entries)
        try container.encode(sharedAvailable, forKey: .sharedAvailable)
        try container.encode(localFileTracked, forKey: .localFileTracked)
        try container.encodeIfPresent(resolvedIcon, forKey: .resolvedIcon)
        try container.encodeIfPresent(panels, forKey: .panels)
        try container.encodeIfPresent(isConfigured, forKey: .isConfigured)
    }
}

/// The User layer when it can't live in `.percolator.local.json` (a non-git project, or a migration whose write
/// failed). Persisted in the project row. Added in 49 (#248).
public struct ProjectUserSettings: Codable, Hashable, Sendable {
    public var tint: String?
    public var icon: ProjectIcon?
    public var model: String?
    public var effort: String?
    public var permissionMode: String?
    /// Added in 82 (#271).
    public var imageSize: String?
    /// A non-git project's panel settings, by panel name (ADR 0058); never set in a git project. Added in 228 (#1565).
    public var panels: [String: PanelSettings]?

    public init(
        tint: String? = nil, icon: ProjectIcon? = nil, model: String? = nil, effort: String? = nil, permissionMode: String? = nil,
        imageSize: String? = nil, panels: [String: PanelSettings]? = nil
    ) {
        self.panels = panels
        self.imageSize = imageSize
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
            case .imageSize: imageSize.map { .string($0) }
            case .reuseWorktrees, .poolMaxFree, .poolIdleDays, .poolWipe, .defaultWorkspace, .autoCompactAfter, .idleCompaction, .autoResumeOnLimit,
                 .setupCommand, .setupWait, .setupCopy, .setupLink, .teardownCommand,
                 .mergeQueueVerify, .mergeQueueLanded, .mergeQueueUpdatesFolder, .landingMethod, .landingWhen, .muteSimulatorsDuringTests,
                 .issuePrompt, .disposable: nil
            }
        }
        set {
            if key.isGitOnly { return }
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
            case .imageSize: imageSize = string
            case .icon, .reuseWorktrees, .poolMaxFree, .poolIdleDays, .poolWipe, .defaultWorkspace, .autoCompactAfter, .idleCompaction, .autoResumeOnLimit,
                 .setupCommand, .setupWait, .setupCopy, .setupLink, .teardownCommand,
                 .mergeQueueVerify, .mergeQueueLanded, .mergeQueueUpdatesFolder, .landingMethod, .landingWhen, .muteSimulatorsDuringTests,
                 .issuePrompt, .disposable: break
            }
        }
    }

    public var isEmpty: Bool { tint == nil && icon == nil && model == nil && effort == nil && permissionMode == nil && imageSize == nil && (panels ?? [:]).isEmpty }

    private enum CodingKeys: String, CodingKey { case tint, icon, model, effort, permissionMode, imageSize, panels }

    /// Tolerant per field for the icon: a shape this peer doesn't know (including the withdrawn `{"automatic": true}`
    /// and its `iconAutomatic` marker, which is ignored) reads as no icon, the rest still decodes (#133).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tint = try container.decodeIfPresent(String.self, forKey: .tint)
        icon = (try? container.decodeIfPresent(ProjectIcon.self, forKey: .icon)) ?? nil
        model = try container.decodeIfPresent(String.self, forKey: .model)
        effort = try container.decodeIfPresent(String.self, forKey: .effort)
        permissionMode = try container.decodeIfPresent(String.self, forKey: .permissionMode)
        imageSize = (try? container.decodeIfPresent(String.self, forKey: .imageSize)) ?? nil
        panels = PanelSettings.lossyMap(container, forKey: .panels)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(tint, forKey: .tint)
        try container.encodeIfPresent(icon, forKey: .icon)
        try container.encodeIfPresent(model, forKey: .model)
        try container.encodeIfPresent(effort, forKey: .effort)
        try container.encodeIfPresent(permissionMode, forKey: .permissionMode)
        try container.encodeIfPresent(imageSize, forKey: .imageSize)
        try container.encodeIfPresent(panels, forKey: .panels)
    }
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

/// `project.settings` (#1382): the settings of the project `sessionID` belongs to, after writing `changes` (nil or empty =
/// read only) into the User layer, or the Shared one when `shared` is true. Every change is validated before any is
/// written. Answered with the updated `Project`. Strict: an unknown key or a malformed change fails the request. Added in 196.
public struct ProjectSettingsParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var changes: [ProjectSettingKey: SettingChange]?
    public var shared: Bool?

    public init(sessionID: SessionID, changes: [ProjectSettingKey: SettingChange]? = nil, shared: Bool? = nil) {
        self.sessionID = sessionID
        self.changes = changes
        self.shared = shared
    }
}

/// A project's worktree pool (#748): free slots (released, kept warm for the next worktree) and held ones (a session
/// works in them). Added in 103 (#750).
public struct WorktreePoolCounts: Codable, Hashable, Sendable {
    public var free: Int
    public var held: Int

    public init(free: Int, held: Int) {
        self.free = free
        self.held = held
    }

    private enum CodingKeys: String, CodingKey { case free, held }

    /// Both required, neither negative.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        free = try container.decode(Int.self, forKey: .free)
        held = try container.decode(Int.self, forKey: .held)
        guard free >= 0, held >= 0 else {
            throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "negative count"))
        }
    }
}

/// The worktree pool keys' accepted values and built-ins (#750), shared by the daemon (validation, `ResolvedWorktreeReuse`)
/// and clients (Settings ranges).
public enum WorktreePoolRules {
    public static let maxFreeRange = 0...64
    public static let idleDaysRange = 1...365
    public static let defaultMaxFree = 4
    public static let defaultIdleDays = 7
    public static let maxWipe = 32
    public static let maxWipeBytes = 256
}
