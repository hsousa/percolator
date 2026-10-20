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
    /// (`.percolator.json`, and the local file when git tracks it) are gated together; the global config and an untracked
    /// local file are always trusted.
    public func loadWithTrust(
        repositoryRoot: URL?, trustsLocalLayer: Bool = false, approvedHash: String?
    ) -> (config: ResolvedConfig, issues: [ConfigIssue], trust: Trust) {
        var issues: [ConfigIssue] = []
        var layers: [(url: URL, isRepository: Bool, isTrusted: Bool)] = [(paths.configFile, false, true)]
        if let repositoryRoot {
            layers.append((repositoryRoot.appending(path: Self.repositoryFileName), true, false))
            layers.append((repositoryRoot.appending(path: Self.localFileName), true, trustsLocalLayer))
        }
        let configs = layers.map { read($0.url, issues: &issues) }
        var items: [TrustItem] = []
        for (layer, config) in zip(layers, configs) where !layer.isTrusted {
            var config = config
            config?.claude = nil
            items += config?.trustGatedItems(file: layer.url.lastPathComponent) ?? []
        }
        let hash = items.isEmpty ? nil : Self.hash(of: items)
        let honoured = hash != nil && hash == approvedHash
        var merged = PercolatorConfig()
        for (layer, config) in zip(layers, configs) {
            guard var config else { continue }
            if layer.isRepository, config.claude != nil {
                issues.append(ConfigIssue(file: layer.url.path, message: #""claude" is only allowed in the global config; ignored"#))
                config.claude = nil
            }
            if layer.isRepository, config.remote != nil {
                issues.append(ConfigIssue(file: layer.url.path, message: #""remote" is only allowed in the global config; ignored"#))
                config.remote = nil
            }
            if !layer.isTrusted && !honoured {
                config = config.removingTrustedOnlyKeys(file: layer.url.path, issues: &issues)
            }
            merged = merged.merging(config)
        }
        if let settings = merged.claude?.settings {
            merged.claude?.settings = validatedClaudeSettings(settings, issues: &issues)
        }
        if merged.remote?.enabled == true, merged.remote?.bind?.isEmpty ?? true {
            issues.append(ConfigIssue(file: paths.configFile.path, message: Self.remoteWithoutBind))
        }
        return (ResolvedConfig(merged), issues, Trust(hash: hash, items: items, honoured: honoured))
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

    private func read(_ url: URL, issues: inout [ConfigIssue]) -> PercolatorConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            let decoder = JSONDecoder()
            decoder.allowsJSON5 = true
            let config = try decoder.decode(PercolatorConfig.self, from: data)
            if let object = try JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any] {
                for key in object.keys.sorted() where !PercolatorConfig.knownKeys.contains(key) {
                    issues.append(ConfigIssue(file: url.path, message: #"Unknown key "\#(key)""#))
                }
            }
            return config
        } catch {
            issues.append(ConfigIssue(file: url.path, message: "Invalid config: \(error.localizedDescription)"))
            return nil
        }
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
