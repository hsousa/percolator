import CryptoKit
import Foundation
import PercolatorProtocol
import SlotsClient

public struct ConfigIssue: Sendable, Equatable {
    public var file: String
    public var message: String
}

/// Reads defaults → global → `<repo>/.percolator.json` → `<repo>/.percolator.local.json`.
/// Never throws: broken layers are skipped and reported as issues.
/// Repo layers and the local file can't set trusted-only keys (commands, agent permissions, env, system prompt) unless
/// approved (#26, #37, #517).
public struct ConfigLoader: Sendable {
    public static let repositoryFileName = ".percolator.json"
    public static let localFileName = ".percolator.local.json"

    let paths: PercolatorPaths

    public init(paths: PercolatorPaths) {
        self.paths = paths
    }

    /// What the gated layers ask to run, and whether it is honoured.
    public struct Trust: Sendable, Equatable {
        /// Identifies exactly `items` (every gate); nil when there are none. What the person is shown and approves.
        public var hash: String?
        public var items: [TrustItem]
        /// True when there are items and every gate is honoured, so all of them were applied.
        public var honoured: Bool
        /// `.percolator.json` and a local file git tracks: approved by `Project.trustedConfigHash`.
        public var shared: Gate
        /// An untracked local file: approved by `Project.trustedLocalHash` (the daemon's own write or the person, #517).
        public var local: Gate
        /// The checkout's `.claude/settings.json`/`.mcp.json` (#518): approved by `Project.trustedClaudeFiles`, judged on the
        /// workspace a launch runs in (#1271), never part of the shared hash.
        public var claude: ClaudeGate
    }

    /// The Claude project files of one checkout and whether a launch there uses them.
    public struct ClaudeGate: Sendable, Equatable {
        public var items: [TrustItem]
        /// No files, or the items are exactly the approved ones. A link, oversized or unreadable file still launches without
        /// them (the launch also wants every item hashed).
        public var honoured: Bool

        init(items: [TrustItem], approved: [TrustItem]?) {
            self.items = items
            honoured = items.isEmpty || items == approved
        }
    }

    /// One approval's items and whether they apply.
    public struct Gate: Sendable, Equatable {
        public var items: [TrustItem]
        /// Identifies exactly `items`; nil when there are none.
        public var hash: String?
        /// Nothing gated, or `hash` is the approved one.
        public var honoured: Bool

        init(items: [TrustItem], approvedHash: String?) {
            self.items = items
            hash = items.isEmpty ? nil : ConfigLoader.hash(of: items)
            honoured = hash == nil || hash == approvedHash
        }
    }

    /// Who `.percolator.local.json` belongs to.
    public enum LocalLayer: Sendable, Equatable {
        /// Git tracks it (or it is a link or a case variant): the repo's, gated with `.percolator.json`.
        case repo
        /// Untracked: the person's, but anything working in the project can write it, so its gated items apply only while
        /// they hash to `approvedHash` (ADR 0007).
        case person(approvedHash: String?)
    }

    public func load(repositoryRoot: URL?, localLayer: LocalLayer = .repo) -> (config: ResolvedConfig, issues: [ConfigIssue]) {
        let result = loadWithTrust(repositoryRoot: repositoryRoot, localLayer: localLayer, approvedHash: nil)
        return (result.config, result.issues)
    }

    /// Like `load`, and also applies each gate's items when its approved hash is exactly theirs (#37, #517). The hashes are
    /// taken from the very files this call merges, so what was approved is what runs. `.percolator.json` and a `.repo` local
    /// file are gated together by `approvedHash`; a `.person` local file by its own hash; the global config and
    /// `userSettings` are always trusted. `userSettings` (`Project.userSettings`) sits after `.percolator.json` and before
    /// `.percolator.local.json`. A `userSettings` image icon must lie inside `userSettingsRoot` (the project folder, also for
    /// a project without repo layers); `layers` are the raw per-file configs this same read produced.
    /// `approvedClaudeFiles` (`Project.trustedClaudeFiles`) gates the Claude files found in `claudeRoot` (the workspace a
    /// status is asked for; nil = the repo root, else `userSettingsRoot`), separately from the config hash (#1271).
    /// `localRoot`: the folder of `.percolator.local.json` when it isn't `repositoryRoot` (`readLayers(checkout:projectRoot:)`).
    public func loadWithTrust(
        repositoryRoot: URL?, localRoot: URL? = nil, localLayer: LocalLayer = .repo, approvedHash: String?, userSettings: ProjectUserSettings? = nil,
        userSettingsRoot: URL? = nil, approvedClaudeFiles: [TrustItem]? = nil, claudeRoot: URL? = nil
    ) -> (config: ResolvedConfig, issues: [ConfigIssue], trust: Trust, layers: ConfigLayers) {
        var issues: [ConfigIssue] = []
        var fileIssues: [ConfigIssue] = []
        var userIssues: [ConfigIssue] = []
        var layers: [Layer] = [readLayer(paths.configFile, repositoryRoot: nil, gate: .none, issues: &fileIssues)]
        // What only the global config can cause: the same for every project (`ConfigLayers.globalIssues`).
        var globalIssues = fileIssues
        if let repositoryRoot {
            layers.append(readLayer(
                repositoryRoot.appending(path: Self.repositoryFileName), repositoryRoot: repositoryRoot, gate: .shared, issues: &fileIssues
            ))
        }
        if let userSettings {
            var config = PercolatorConfig(userSettings: userSettings)
            let icon = Self.validatedIcon(userSettings.icon, repositoryRoot: userSettingsRoot, file: Self.userSettingsSource, issues: &userIssues)
            config.appearance?.icon = icon
            layers.append(Layer(path: Self.userSettingsSource, name: Self.userSettingsSource, gate: .none, config: config))
        }
        var approvedLocalHash: String?
        if let localRoot = repositoryRoot.map({ localRoot ?? $0 }) {
            var gate = LayerGate.shared
            if case .person(let hash) = localLayer {
                gate = .local
                approvedLocalHash = hash
            }
            layers.append(readLayer(
                localRoot.appending(path: Self.localFileName), repositoryRoot: localRoot, gate: gate, issues: &fileIssues
            ))
        }
        issues += fileIssues + userIssues
        // `raw` keeps the files as they are; what the project folder's shared files say about landing neither applies nor is
        // approved here (ADR 0063, `LandingSettings`).
        let raw = ConfigLayers(
            global: layers[0].config, shared: repositoryRoot == nil ? nil : layers[1].config, local: repositoryRoot == nil ? nil : layers[layers.count - 1].config,
            issues: fileIssues, globalIssues: []
        )
        for index in layers.indices where layers[index].gate == .shared {
            layers[index].config?.mergeQueue = nil
            layers[index].config?.landing = nil
        }
        func items(_ gate: LayerGate) -> [TrustItem] {
            layers.filter { $0.gate == gate }.flatMap { $0.config?.trustGatedItems(file: $0.name) ?? [] }
        }
        // What `claude` loads from its folder on its own (#518): the asked workspace, else the repo root, else the non-git
        // project folder.
        let claudeItems = (claudeRoot ?? repositoryRoot ?? userSettingsRoot).map(ClaudeProjectFiles.items(root:)) ?? []
        let shared = Gate(items: items(.shared), approvedHash: approvedHash)
        let local = Gate(items: items(.local), approvedHash: approvedLocalHash)
        let claude = ClaudeGate(items: claudeItems, approved: approvedClaudeFiles)
        let all = shared.items + local.items + claude.items
        let trust = Trust(
            hash: all.isEmpty ? nil : Self.hash(of: all), items: all,
            honoured: !all.isEmpty && shared.honoured && local.honoured && claude.honoured, shared: shared, local: local, claude: claude
        )
        var merged = PercolatorConfig()
        var withheldWorktreeCommand = false
        var setupAwaitsTrust = false, teardownAwaitsTrust = false
        for layer in layers {
            guard var config = layer.config else { continue }
            let honoured = switch layer.gate {
            case .none: true
            case .shared: shared.honoured
            case .local: local.honoured
            }
            if config.worktrees?.setup?.command != nil { setupAwaitsTrust = !honoured }
            if config.worktrees?.teardown?.command != nil { teardownAwaitsTrust = !honoured }
            if !honoured {
                if config.worktrees?.setup?.command != nil { withheldWorktreeCommand = true }
                config = config.removingTrustedOnlyKeys(file: layer.path, issues: &issues)
            }
            merged = merged.merging(config)
        }
        if let settings = merged.claude?.settings {
            var claudeIssues: [ConfigIssue] = []
            merged.claude?.settings = validatedClaudeSettings(settings, issues: &claudeIssues)
            issues += claudeIssues
            globalIssues += claudeIssues
        }
        if let references = merged.sessions?.autoName?.references {
            merged.sessions?.autoName?.references = validatedReferences(references, issues: &issues)
        }
        if let networks = merged.remote?.networks {
            let (kept, refused) = Self.validatedNetworks(networks)
            merged.remote?.networks = kept
            if !refused.isEmpty {
                let issue = ConfigIssue(file: paths.configFile.path, message: Self.remoteNetworksRefused(refused))
                issues.append(issue)
                globalIssues.append(issue)
            }
        }
        if let relays = merged.push?.relays {
            let refused = Self.validatedRelays(relays).refused
            if !refused.isEmpty {
                let issue = ConfigIssue(file: paths.configFile.path, message: Self.pushRelaysRefused(refused))
                issues.append(issue)
                globalIssues.append(issue)
            }
        }
        if merged.remote?.enabled == true, merged.remote?.bind?.isEmpty ?? true, merged.remote?.networks?.isEmpty ?? true {
            let issue = ConfigIssue(file: paths.configFile.path, message: Self.remoteWithoutBind)
            issues.append(issue)
            globalIssues.append(issue)
        }
        var files = raw
        files.unreadable = layers.contains(where: \.unreadable)
        files.globalIssues = globalIssues
        var resolved = ResolvedConfig(merged)
        // Noted only when no honoured layer supplies a setup command (a withheld teardown is silent: nothing to show it in).
        resolved.worktreeSetup.withheldCommand = withheldWorktreeCommand && resolved.worktreeSetup.command == nil
        resolved.worktreeSetup.commandAwaitsTrust = setupAwaitsTrust || teardownAwaitsTrust
        // A launch judges its own workspace against these (the Claude provider's launch).
        resolved.approvedClaudeProjectFiles = approvedClaudeFiles ?? []
        resolved.localSimulatorServices = raw.local?.simulators?.services ?? [:]
        return (resolved, issues, trust, files)
    }

    /// Raw, per-file layers for the settings view: not merged, trust-gated keys kept, global-only keys dropped from the
    /// repo files, icons validated.
    public struct ConfigLayers: Sendable {
        public var global: PercolatorConfig?
        public var shared: PercolatorConfig?
        public var local: PercolatorConfig?
        public var issues: [ConfigIssue]
        /// The global config's own issues (reading its file, `claude.settings`, remote without bind): the same for every
        /// project, logged once under `ConfigIssueLog.globalSource`. A problem in its `sessions.autoName.references` isn't
        /// here: a repo layer can replace that list, so it is the project's.
        public var globalIssues: [ConfigIssue]
        /// A layer's file is there but couldn't be read or isn't valid: what it says is unknown, not absent (#1734).
        public var unreadable = false
    }

    public func readLayers(repositoryRoot: URL?) -> ConfigLayers {
        loadWithTrust(repositoryRoot: repositoryRoot, approvedHash: nil).layers
    }

    /// The layers of one checkout of a git project: its own `.percolator.json`, and the person's `.percolator.local.json`
    /// from the project root (git-excluded, so a worktree never gets one, #1608).
    func readLayers(checkout: URL, projectRoot: URL) -> ConfigLayers {
        loadWithTrust(repositoryRoot: checkout, localRoot: projectRoot, approvedHash: nil).layers
    }

    /// The `ConfigIssue.file` of a problem in `Project.userSettings`.
    static let userSettingsSource = "project settings"

    /// Image icon types (lowercased extensions) and size limit.
    static let iconImageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "pdf", "svg"]
    static let maxIconImageBytes = 1_048_576

    /// `icon`, or nil (with an issue) when it's an emoji icon that isn't one emoji (`EmojiRule`), or an image that isn't a regular image file of at most 1 MiB inside
    /// `repositoryRoot` after symlinks are resolved. Without a root (the global config) an image is never valid.
    static func validatedIcon(_ icon: ProjectIcon?, repositoryRoot: URL?, file: String, issues: inout [ConfigIssue]) -> ProjectIcon? {
        if case .emoji(let emoji) = icon, !EmojiRule.isValid(emoji) {
            issues.append(ConfigIssue(file: file, message: #""appearance.icon" emoji isn't exactly one emoji; ignored"#))
            return nil
        }
        guard case .image(let path) = icon else { return icon }
        func rejected(_ reason: String) -> ProjectIcon? {
            issues.append(ConfigIssue(file: file, message: #""appearance.icon" image "\#(path)" \#(reason); ignored"#))
            return nil
        }
        guard let repositoryRoot else { return rejected("needs a repository; images are only allowed in a repo's config") }
        if case .failure(let rejection) = checkedIconImage(path, repositoryRoot: repositoryRoot) { return rejected(rejection.reason) }
        return icon
    }

    /// Which approval a layer's gated items need: none (global, `userSettings`), `Trust.shared` or `Trust.local`.
    private enum LayerGate { case none, shared, local }

    /// One merged layer: `path` names it in issues, `name` in trust items.
    private struct Layer {
        var path: String
        var name: String
        var gate: LayerGate
        var config: PercolatorConfig?
        /// The file is there but gave no config.
        var unreadable = false
    }

    /// Reads one file; a repo file (`repositoryRoot` set) loses its global-only keys. Its icon is validated either way.
    private func readLayer(_ url: URL, repositoryRoot: URL?, gate: LayerGate, issues: inout [ConfigIssue]) -> Layer {
        var config = read(url, isGlobal: repositoryRoot == nil, issues: &issues)
        // A dangling link too: what it stands for is gone, not unset.
        var info = stat()
        let unreadable = config == nil && (lstat(url.path, &info) == 0 || errno != ENOENT && errno != ENOTDIR)
        if repositoryRoot != nil {
            config = config?.removingGlobalOnlyKeys(file: url.path, issues: &issues)
        }
        let icon = Self.validatedIcon(config?.appearance?.icon, repositoryRoot: repositoryRoot, file: url.path, issues: &issues)
        config?.appearance?.icon = icon
        return Layer(path: url.path, name: url.lastPathComponent, gate: gate, config: config, unreadable: unreadable)
    }

    /// Remote access is on but nothing would listen (also `RemoteStatus.failure`).
    static let remoteWithoutBind = "remote is enabled but no network or bind address is configured"
    static func remoteNetworksRefused(_ entries: [String]) -> String {
        #""remote.networks" entries that aren't a network (tailscale or a subnet like 10.0.0.0/24) are ignored: "#
            + entries.map { #""\#($0)""# }.joined(separator: ", ")
    }

    /// `push.relays` entries that aren't an https origin (#1125).
    static func pushRelaysRefused(_ entries: [String]) -> String {
        #""push.relays" entries that aren't an https origin (like https://push.butitworks.com) are ignored: "#
            + entries.map { #""\#($0)""# }.joined(separator: ", ")
    }

    /// The canonical relay origins, deduplicated in order, and the entries that aren't one (`PushRelay.origin`).
    static func validatedRelays(_ entries: [String]) -> (kept: [String], refused: [String]) {
        var kept: [String] = []
        var refused: [String] = []
        for entry in entries {
            guard let origin = PushRelay.origin(entry) else {
                refused.append(entry)
                continue
            }
            if !kept.contains(origin) { kept.append(origin) }
        }
        return (kept, refused)
    }

    /// The canonical networks, deduplicated in order, and the entries that aren't one (#967, `RemoteNetwork.canonical`).
    static func validatedNetworks(_ entries: [String]) -> (kept: [String], refused: [String]) {
        var kept: [String] = []
        var refused: [String] = []
        for entry in entries {
            guard let network = RemoteNetwork.canonical(entry) else {
                refused.append(entry)
                continue
            }
            if !kept.contains(network) { kept.append(network) }
        }
        return (kept, refused)
    }
    /// The global config names a port `remote.configure` would refuse (#780); the default port is used.
    static let remotePortOutOfRange = #""remote.port" isn't a port (1-65535); ignored"#

    static let issuePromptInvalid = #""sessions.issuePrompt" is text of at most \#(IssuePrompt.maxTemplateBytes) bytes; ignored"#
    static let sleepTabsInvalid = #""browser.sleepTabs" is true or false; ignored"#
    static let issueSectionInvalid = #""browser.issueSection" is true or false; ignored"#
    static let memoryLimitInvalid = #""browser.memoryLimitGB" is a whole number of GB (0 = no limit); ignored"#
    static let muteDuringTestsInvalid = #""simulators.muteDuringTests" is true or false; ignored"#

    /// What `SimulatorsConfig` drops from a raw `simulators.services` value: one issue per unknown id or non-bool value, or
    /// one for a value that isn't a map at all (#1322, ADR 0045).
    static func simulatorServicesIssues(_ services: Any, file: String) -> [ConfigIssue] {
        guard let map = services as? [String: Any] else {
            return services is NSNull
                ? [] : [ConfigIssue(file: file, message: #""simulators.services" isn't a map of service ids to true or false; ignored"#)]
        }
        var issues: [ConfigIssue] = []
        for (id, value) in map.sorted(by: { $0.key < $1.key }) {
            if !SlotsSimServices.isKnown(id) {
                let known = SlotsSimServices.ids.joined(separator: ", ")
                issues.append(ConfigIssue(file: file, message: #""simulators.services.\#(id)" isn't a service id (\#(known)); ignored"#))
            } else if !isJSONBool(value) {
                issues.append(ConfigIssue(file: file, message: #""simulators.services.\#(id)" isn't true or false; ignored"#))
            }
        }
        return issues
    }

    /// What `PanelsConfig` drops from a raw `panels` value (ADR 0058): one issue per panel that isn't a table, per member of
    /// the wrong type or unknown, and one for a value that isn't a map at all. The layout before it (`panels.refresh.<name>`,
    /// `panels.projects.<id>`) is one issue per old table.
    static func panelsIssues(_ panels: Any, file: String) -> [ConfigIssue] {
        func issue(_ message: String) -> ConfigIssue { ConfigIssue(file: file, message: message) }
        guard !(panels is NSNull) else { return [] }
        guard let map = panels as? [String: Any] else { return [issue(#""panels" isn't a map of panel names to settings; ignored"#)] }
        let modes = PanelRefreshMode.allCases.map(\.rawValue).joined(separator: ", ")
        let known: Set<String> = ["refresh", "every", "props"]
        var issues: [ConfigIssue] = []
        for (name, value) in map.sorted(by: { $0.key < $1.key }) where !(value is NSNull) {
            let path = "panels.\(name)"
            guard let table = value as? [String: Any] else {
                issues.append(issue(#""\#(path)" isn't a table of refresh, every and props; ignored"#))
                continue
            }
            let unknown = table.keys.filter { !known.contains($0) }.sorted()
            if !unknown.isEmpty, known.contains(name) || name == "projects" {
                issues.append(issue(#""\#(path)" is the old layout; ignored: settings are per panel now, like "panels.\#(unknown[0]).refresh""#))
                continue
            }
            issues += unknown.map { issue(#"Unknown key "\#(path).\#($0)""#) }
            if let refresh = table["refresh"], !(refresh is NSNull), (refresh as? String).flatMap(PanelRefreshMode.init(rawValue:)) == nil {
                issues.append(issue(#""\#(path).refresh" isn't one of \#(modes); ignored"#))
            }
            if let every = table["every"], !(every is NSNull), !isWholeNumber(every) {
                issues.append(issue(#""\#(path).every" isn't a number of seconds; ignored"#))
            }
            if let props = table["props"] as? [String: Any] {
                for (prop, value) in props.sorted(by: { $0.key < $1.key }) where !JSONSerialization.isValidJSONObject([value]) {
                    issues.append(issue(#""\#(path).props.\#(prop)" holds a number JSON can't carry (Infinity or NaN); ignored"#))
                }
            } else if let props = table["props"], !(props is NSNull) {
                issues.append(issue(#""\#(path).props" isn't a table of prop values; ignored"#))
            }
        }
        return issues
    }

    /// What `JSONDecoder` reads as an `Int`: a number that isn't a bool and has no fraction.
    private static func isWholeNumber(_ value: Any) -> Bool {
        guard let number = value as? NSNumber, !isJSONBool(value) else { return false }
        return number.doubleValue.rounded() == number.doubleValue && Swift.abs(number.doubleValue) < 9e15
    }

    /// `JSONSerialization` reads a bool as an `NSNumber` backed by `CFBoolean`.
    private static func isJSONBool(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// `disk.lowSpace` isn't a number >= 0 (#803); the default threshold applies.
    static let lowSpaceInvalid = #""disk.lowSpace" isn't a number of GB >= 0; ignored"#
    /// `disk.idleBuildHours` isn't a number >= 0; the default applies.
    static let idleBuildHoursInvalid = #""disk.idleBuildHours" isn't a number of hours >= 0; ignored"#
    /// `disk.buildLimit` isn't a number >= 0; the default limit applies.
    static let buildLimitInvalid = #""disk.buildLimit" isn't a number of GB >= 0; ignored"#

    static let planApprovalInvalid = #""sessions.planApproval" isn't "ask" or "allow"; plans ask the person"#
    static let historyAccessInvalid = #""agent.historyAccess" isn't "host", "project" or "off"; agents read no history"#

    /// SHA-256 over the items' file, key and value, in a fixed order and unambiguous framing.
    static func hash(of items: [TrustItem]) -> String {
        var data = Data()
        for item in items.sorted(by: { ($0.file, $0.key, $0.value) < ($1.file, $1.key, $1.value) }) {
            for field in [item.file, item.key, item.value] {
                data.append(contentsOf: withUnsafeBytes(of: UInt64(field.utf8.count).bigEndian) { Array($0) })
                data.append(contentsOf: field.utf8)
            }
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A missing file is no layer and no issue; one that exists but can't be read (permissions, a directory, any other
    /// error) is skipped with an issue.
    private func read(_ url: URL, isGlobal: Bool, issues: inout [ConfigIssue]) -> PercolatorConfig? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if Self.isMissing(error) { return nil }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            let reason = isDirectory ? "it is a directory" : Self.readFailureReason(error)
            issues.append(ConfigIssue(file: url.path, message: "Couldn't read config: \(reason); ignored"))
            return nil
        }
        do {
            let decoder = JSONDecoder()
            decoder.allowsJSON5 = true
            var config = try decoder.decode(PercolatorConfig.self, from: data)
            if let size = config.attachments?.imageSize, ImageSizePreset(setting: size) == nil {
                // #271: a name that isn't a preset would read as no override; say so and drop it from this layer.
                let names = ImageSizePreset.allCases.map(\.rawValue).joined(separator: ", ")
                issues.append(ConfigIssue(file: url.path, message: #""attachments.imageSize" "\#(size)" isn't one of \#(names); ignored"#))
                config.attachments?.imageSize = nil
            }
            if let rules = config.disk?.disposable {
                config.disk?.disposable = isGlobal
                    ? Self.refusingGlobalDisposable(file: url.path, issues: &issues)
                    : Self.validatedDisposable(rules, file: url.path, issues: &issues)
            }
            if let object = try JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any] {
                // `AppearanceConfig` reads an icon it can't decode as none; say so (and not its keys again).
                let rawIcon = (object["appearance"] as? [String: Any])?["icon"]
                let undecodedIcon = config.appearance?.icon == nil && rawIcon.map { !($0 is NSNull) } == true
                let skipping: Set<String> = undecodedIcon ? ["appearance.icon"] : []
                for keyPath in PercolatorConfig.schema.unknownKeys(in: object, skipping: skipping) {
                    issues.append(ConfigIssue(file: url.path, message: #"Unknown key "\#(keyPath)""#))
                }
                if undecodedIcon {
                    issues.append(ConfigIssue(file: url.path, message: #""appearance.icon" isn't a symbol, emoji or image icon; ignored"#))
                }
                // `RemoteConfig` reads a port outside 1-65535 as none (#780); say so, where `remote` applies at all.
                if isGlobal, config.remote?.port == nil, (object["remote"] as? [String: Any])?["port"] is NSNumber {
                    issues.append(ConfigIssue(file: url.path, message: Self.remotePortOutOfRange))
                }
                if isGlobal, config.sessions?.invalidPlanApproval == true {
                    issues.append(ConfigIssue(file: url.path, message: Self.planApprovalInvalid))
                }
                if isGlobal, let access = config.agent?.historyAccess, access.value == nil {
                    issues.append(ConfigIssue(file: url.path, message: Self.historyAccessInvalid))
                }
                // `PanelsConfig` drops an entry of the wrong type (ADR 0058); say so.
                if let panels = object["panels"] { issues += Self.panelsIssues(panels, file: url.path) }
                // `SimulatorsConfig` drops an unknown service id or a value that isn't a bool (#1322); say so.
                if let services = (object["simulators"] as? [String: Any])?["services"] {
                    issues += Self.simulatorServicesIssues(services, file: url.path)
                }
                if config.simulators?.muteDuringTests == nil, let raw = (object["simulators"] as? [String: Any])?["muteDuringTests"], !(raw is NSNull) {
                    issues.append(ConfigIssue(file: url.path, message: Self.muteDuringTestsInvalid))
                }
                if config.browser?.sleepTabs == nil, let raw = (object["browser"] as? [String: Any])?["sleepTabs"], !(raw is NSNull) {
                    issues.append(ConfigIssue(file: url.path, message: Self.sleepTabsInvalid))
                }
                if config.browser?.issueSection == nil, let raw = (object["browser"] as? [String: Any])?["issueSection"], !(raw is NSNull) {
                    issues.append(ConfigIssue(file: url.path, message: Self.issueSectionInvalid))
                }
                if config.browser?.memoryLimitGB == nil, let raw = (object["browser"] as? [String: Any])?["memoryLimitGB"], !(raw is NSNull) {
                    issues.append(ConfigIssue(file: url.path, message: Self.memoryLimitInvalid))
                }
                if config.sessions?.issuePrompt == nil, let raw = (object["sessions"] as? [String: Any])?["issuePrompt"], !(raw is NSNull),
                   (raw as? String).map({ $0.utf8.count > IssuePrompt.maxTemplateBytes }) ?? true {
                    issues.append(ConfigIssue(file: url.path, message: Self.issuePromptInvalid))
                }
                // `DiskConfig` reads a `lowSpace` that isn't a number >= 0 as none (#803); say so.
                let rawLowSpace = (object["disk"] as? [String: Any])?["lowSpace"]
                if config.disk?.lowSpace == nil, let rawLowSpace, !(rawLowSpace is NSNull) {
                    // A repo layer's valid value gets the global-only issue from `removingGlobalOnlyKeys`; an invalid one here.
                    issues.append(ConfigIssue(
                        file: url.path, message: isGlobal ? Self.lowSpaceInvalid : #""disk.lowSpace" is only allowed in the global config; ignored"#
                    ))
                }
                if config.disk?.buildLimit == nil, let raw = (object["disk"] as? [String: Any])?["buildLimit"], !(raw is NSNull) {
                    issues.append(ConfigIssue(
                        file: url.path, message: isGlobal ? Self.buildLimitInvalid : #""disk.buildLimit" is only allowed in the global config; ignored"#
                    ))
                }
                if config.disk?.idleBuildHours == nil, let raw = (object["disk"] as? [String: Any])?["idleBuildHours"], !(raw is NSNull) {
                    issues.append(ConfigIssue(
                        file: url.path,
                        message: isGlobal ? Self.idleBuildHoursInvalid : #""disk.idleBuildHours" is only allowed in the global config; ignored"#
                    ))
                }
            }
            return config
        } catch {
            issues.append(ConfigIssue(file: url.path, message: "Invalid config: \(error.localizedDescription)"))
            return nil
        }
    }

    /// No such file (also a dangling symbolic link or a missing parent folder).
    /// The POSIX error's text ("Permission denied") when the failure carries one, else the trimmed description.
    private static func readFailureReason(_ error: any Error) -> String {
        let nsError = error as NSError
        let posix = nsError.domain == NSPOSIXErrorDomain ? nsError : nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        if let posix, posix.domain == NSPOSIXErrorDomain { return String(cString: strerror(Int32(posix.code))) }
        return error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    }

    private static func isMissing(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileReadNoSuchFile.rawValue || error.code == CocoaError.fileNoSuchFile.rawValue {
            return true
        }
        let posix = error.domain == NSPOSIXErrorDomain ? error : error.userInfo[NSUnderlyingErrorKey] as? NSError
        return posix?.domain == NSPOSIXErrorDomain && (posix?.code == Int(ENOENT) || posix?.code == Int(ENOTDIR))
    }

    /// `disk.disposable` is a project's declaration (ADR 0017): the global config can't set it for every project.
    private static func refusingGlobalDisposable(file: String, issues: inout [ConfigIssue]) -> [DisposableRule]? {
        issues.append(ConfigIssue(file: file, message: #""disk.disposable" is only allowed in a project's config; ignored"#))
        return nil
    }

    /// Drops refused `disk.disposable` rules (`DisposableRule.check`) and those past `maxRules`, reporting each. The layer
    /// keeps the list (possibly empty) so it still replaces an earlier layer's.
    static func validatedDisposable(_ rules: [DisposableRule], file: String, issues: inout [ConfigIssue]) -> [DisposableRule] {
        if rules.count > DisposableRule.maxRules {
            issues.append(ConfigIssue(
                file: file,
                message: #""disk.disposable": only the first \#(DisposableRule.maxRules) of \#(rules.count) are used; the rest are ignored"#
            ))
        }
        return rules.prefix(DisposableRule.maxRules).enumerated().compactMap { index, rule in
            if case .failure(let refusal) = rule.check() {
                issues.append(ConfigIssue(file: file, message: #""disk.disposable[\#(index)]" "\#(rule.glob)" \#(refusal.reason); ignored"#))
                return nil
            }
            return rule
        }
    }

    /// Drops references whose pattern doesn't compile or has no `(?<id>…)` group, and the `resolve` of one whose argv is
    /// empty or starts with an empty program (the pattern stays), reporting each.
    static let maxReferences = 16

    private func validatedReferences(_ references: [ReferenceConfig], issues: inout [ConfigIssue]) -> [ReferenceConfig] {
        let file = paths.configFile.path
        var kept: [ReferenceConfig] = []
        if references.count > Self.maxReferences {
            issues.append(ConfigIssue(file: file, message: #""sessions.autoName.references": only the first \#(Self.maxReferences) of \#(references.count) are used; the rest are ignored"#))
        }
        for (index, reference) in references.prefix(Self.maxReferences).enumerated() {
            let name = "sessions.autoName.references[\(index)]"
            do {
                // The engine that matches prompts (ReferenceMatcher uses ICU), so what passes here is what runs.
                _ = try NSRegularExpression(pattern: reference.pattern)
            } catch {
                issues.append(ConfigIssue(file: file, message: #""\#(name)": Invalid pattern "\#(reference.pattern)": \#(error.localizedDescription); ignored"#))
                continue
            }
            guard reference.pattern.contains("(?<id>") else {
                issues.append(ConfigIssue(file: file, message: #""\#(name)": pattern "\#(reference.pattern)" needs an (?<id>…) group; ignored"#))
                continue
            }
            var reference = reference
            if let resolve = reference.resolve, resolve.first?.isEmpty ?? true {
                issues.append(ConfigIssue(file: file, message: #""\#(name).resolve" is empty; ignored"#))
                reference.resolve = nil
            }
            kept.append(reference)
        }
        return kept
    }

    /// Drops `claude.settings` entries whose folder or file isn't an absolute path (they'd resolve against the daemon's
    /// working directory) and reports keys that name the same folder, where the last one in sort order wins.
    private func validatedClaudeSettings(_ settings: [String: String], issues: inout [ConfigIssue]) -> [String: String] {
        let file = paths.configFile.path
        var kept: [String: String] = [:]
        var byFolder: [String: [String]] = [:]
        for (key, value) in settings.sorted(by: { $0.key < $1.key }) {
            guard let folder = ResolvedConfig.absolutePath(key), ResolvedConfig.absolutePath(value) != nil else {
                issues.append(ConfigIssue(file: file, message: #""claude.settings" entry "\#(key)": "\#(value)" needs absolute paths (or ~); ignored"#))
                continue
            }
            kept[key] = value
            byFolder[folder, default: []].append(key)
        }
        for (folder, keys) in byFolder.sorted(by: { $0.key < $1.key }) where keys.count > 1 {
            issues.append(ConfigIssue(
                file: file,
                message: #""claude.settings" keys \#(keys.map { "\"\($0)\"" }.joined(separator: " and ")) both mean \#(folder); using "\#(keys[keys.count - 1])""#
            ))
        }
        return kept
    }
}
