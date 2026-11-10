import CryptoKit
import Foundation
import PercolatorProtocol

public struct ConfigIssue: Sendable, Equatable {
    public var file: String
    public var message: String
}

/// Reads defaults → global → `<repo>/.percolator.json` → `<repo>/.percolator.local.json`.
/// Never throws: broken layers are skipped and reported as issues.
/// Repo layers can't set trusted-only keys (commands, agent permissions, env, system prompt) unless the local layer is trusted (#26).
public struct ConfigLoader: Sendable {
    public static let repositoryFileName = ".percolator.json"
    public static let localFileName = ".percolator.local.json"

    let paths: PercolatorPaths

    public init(paths: PercolatorPaths) {
        self.paths = paths
    }

    /// What the repo's committed layers ask to run, and whether it is honoured.
    public struct Trust: Sendable, Equatable {
        /// Identifies exactly `items`; nil when there are none.
        public var hash: String?
        public var items: [TrustItem]
        /// True when `hash` is the approved one, so the repo's commands were applied.
        public var honoured: Bool
    }

    /// `trustsLocalLayer` must be true only when `.percolator.local.json` is untracked by git;
    /// otherwise it came from the repo and gets the same restrictions as `.percolator.json`.
    public func load(repositoryRoot: URL?, trustsLocalLayer: Bool = false) -> (config: ResolvedConfig, issues: [ConfigIssue]) {
        let result = loadWithTrust(repositoryRoot: repositoryRoot, trustsLocalLayer: trustsLocalLayer, approvedHash: nil)
        return (result.config, result.issues)
    }

    /// Like `load`, and also applies the repo's committed commands when `approvedHash` is exactly their hash (#37). The
    /// hash is taken from the very files this call merges, so what was approved is what runs. Layers that are the repo's
    /// (`.percolator.json`, and the local file when git tracks it) are gated together; the global config, `userSettings`
    /// and an untracked local file are always trusted. `userSettings` (`Project.userSettings`) sits after `.percolator.json`
    /// and before `.percolator.local.json`. A `userSettings` image icon must lie inside `userSettingsRoot` (the project folder,
    /// also for a project without repo layers); `layers` are the raw per-file configs this same read produced.
    public func loadWithTrust(
        repositoryRoot: URL?, trustsLocalLayer: Bool = false, approvedHash: String?, userSettings: ProjectUserSettings? = nil,
        userSettingsRoot: URL? = nil
    ) -> (config: ResolvedConfig, issues: [ConfigIssue], trust: Trust, layers: ConfigLayers) {
        var issues: [ConfigIssue] = []
        var fileIssues: [ConfigIssue] = []
        var userIssues: [ConfigIssue] = []
        var layers: [Layer] = [readLayer(paths.configFile, repositoryRoot: nil, isTrusted: true, issues: &fileIssues)]
        // What only the global config can cause: the same for every project (`ConfigLayers.globalIssues`).
        var globalIssues = fileIssues
        if let repositoryRoot {
            layers.append(readLayer(
                repositoryRoot.appending(path: Self.repositoryFileName), repositoryRoot: repositoryRoot, isTrusted: false, issues: &fileIssues
            ))
        }
        if let userSettings {
            var config = PercolatorConfig(userSettings: userSettings)
            let icon = Self.validatedIcon(userSettings.icon, repositoryRoot: userSettingsRoot, file: Self.userSettingsSource, issues: &userIssues)
            config.appearance?.icon = icon
            layers.append(Layer(path: Self.userSettingsSource, name: Self.userSettingsSource, isTrusted: true, config: config))
        }
        if let repositoryRoot {
            layers.append(readLayer(
                repositoryRoot.appending(path: Self.localFileName), repositoryRoot: repositoryRoot, isTrusted: trustsLocalLayer,
                issues: &fileIssues
            ))
        }
        issues += fileIssues + userIssues
        var items: [TrustItem] = []
        for layer in layers where !layer.isTrusted {
            items += layer.config?.trustGatedItems(file: layer.name) ?? []
        }
        let hash = items.isEmpty ? nil : Self.hash(of: items)
        let honoured = hash != nil && hash == approvedHash
        var merged = PercolatorConfig()
        for layer in layers {
            guard var config = layer.config else { continue }
            if !layer.isTrusted && !honoured {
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
        if merged.remote?.enabled == true, merged.remote?.bind?.isEmpty ?? true {
            let issue = ConfigIssue(file: paths.configFile.path, message: Self.remoteWithoutBind)
            issues.append(issue)
            globalIssues.append(issue)
        }
        let raw = ConfigLayers(
            global: layers[0].config, shared: repositoryRoot == nil ? nil : layers[1].config, local: repositoryRoot == nil ? nil : layers[layers.count - 1].config,
            issues: fileIssues, globalIssues: globalIssues
        )
        return (ResolvedConfig(merged), issues, Trust(hash: hash, items: items, honoured: honoured), raw)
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
    }

    public func readLayers(repositoryRoot: URL?) -> ConfigLayers {
        loadWithTrust(repositoryRoot: repositoryRoot, approvedHash: nil).layers
    }

    /// The `ConfigIssue.file` of a problem in `Project.userSettings`.
    static let userSettingsSource = "project settings"

    /// Image icon types (lowercased extensions) and size limit.
    static let iconImageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "pdf", "svg"]
    static let maxIconImageBytes = 1_048_576

    /// `icon`, or nil (with an issue) when it's an image that isn't a regular image file of at most 1 MiB inside
    /// `repositoryRoot` after symlinks are resolved. Without a root (the global config) an image is never valid.
    static func validatedIcon(_ icon: ProjectIcon?, repositoryRoot: URL?, file: String, issues: inout [ConfigIssue]) -> ProjectIcon? {
        guard case .image(let path) = icon else { return icon }
        func rejected(_ reason: String) -> ProjectIcon? {
            issues.append(ConfigIssue(file: file, message: #""appearance.icon" image "\#(path)" \#(reason); ignored"#))
            return nil
        }
        guard let repositoryRoot else { return rejected("needs a repository; images are only allowed in a repo's config") }
        if case .failure(let rejection) = checkedIconImage(path, repositoryRoot: repositoryRoot) { return rejected(rejection.reason) }
        return icon
    }

    /// One merged layer: `path` names it in issues, `name` in trust items.
    private struct Layer {
        var path: String
        var name: String
        var isTrusted: Bool
        var config: PercolatorConfig?
    }

    /// Reads one file; a repo file (`repositoryRoot` set) loses its global-only keys. Its icon is validated either way.
    private func readLayer(_ url: URL, repositoryRoot: URL?, isTrusted: Bool, issues: inout [ConfigIssue]) -> Layer {
        var config = read(url, issues: &issues)
        if repositoryRoot != nil {
            config = config?.removingGlobalOnlyKeys(file: url.path, issues: &issues)
        }
        let icon = Self.validatedIcon(config?.appearance?.icon, repositoryRoot: repositoryRoot, file: url.path, issues: &issues)
        config?.appearance?.icon = icon
        return Layer(path: url.path, name: url.lastPathComponent, isTrusted: isTrusted, config: config)
    }

    /// Remote access is on but nothing would listen (also `RemoteStatus.failure`).
    static let remoteWithoutBind = "remote is enabled but no bind address is configured"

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
    private func read(_ url: URL, issues: inout [ConfigIssue]) -> PercolatorConfig? {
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
            if let object = try JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any] {
                // `AppearanceConfig` reads an icon it can't decode as none; say so (and not its keys again).
                let rawIcon = (object["appearance"] as? [String: Any])?["icon"]
                let undecodedIcon = config.appearance?.icon == nil && rawIcon.map { !($0 is NSNull) } == true
                let skipping: Set<String> = undecodedIcon ? ["appearance.icon"] : []
                for keyPath in PercolatorConfig.schema.unknownKeys(in: object, skipping: skipping) {
                    issues.append(ConfigIssue(file: url.path, message: #"Unknown key "\#(keyPath)""#))
                }
                if undecodedIcon {
                    issues.append(ConfigIssue(file: url.path, message: #""appearance.icon" isn't a symbol or image icon; ignored"#))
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
