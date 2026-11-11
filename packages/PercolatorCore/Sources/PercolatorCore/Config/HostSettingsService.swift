import Foundation
import PercolatorProtocol
import Slots
import Synchronization

/// Serializes the daemon's writers of the global `config.json` (`RemoteConfigWriter`, `HostSettingsService`): each is a
/// read-modify-write, and two at once would lose one's change.
enum GlobalConfigWrites {
    private static let lock = Mutex(())

    static func run(_ body: () throws -> Void) throws {
        try lock.withLock { _ in try body() }
    }
}

/// `host.setSetting` (#212): edits one allowlisted host setting and publishes the result (`host.settings`,
/// `Snapshot.hostSettings`). Config keys go through `ConfigFileEditor` to the global `config.json` (comments and other
/// keys kept); pool budgets through `PoolConfig.setBudget` to xcslot's `config.json`. Every write, then a re-resolve and a
/// publish; resolves run one at a time in call order, so the last value published reflects every write before it.
actor HostSettingsService {
    /// The read-only parts of `HostSettings`, asked on each resolve.
    struct Probes: Sendable {
        var appleModelAvailable: @Sendable () async -> Bool?
        var userShimsInstalled: @Sendable () async -> Bool?

        static let none = Probes(appleModelAvailable: { nil }, userShimsInstalled: { nil })
        /// The real ones: FoundationModels availability; `xcslot shims install`'s shims in the daemon process's user
        /// shims dir (`ShimDirectory.user`, this process's env: never the injected one, which may never answer).
        static let system = Probes(
            appleModelAvailable: { SystemOnDeviceNameModel.availableNow },
            userShimsInstalled: { ShimInstaller.isInstalled(in: ShimDirectory.user(environment: ProcessInfo.processInfo.environment)) }
        )
    }

    /// What a valid `host.setSetting` changes.
    enum Edit: Equatable, Sendable {
        /// A key path in the global `config.json`; nil removes it.
        case config([String], ConfigFileEditor.JSONValue?)
        case poolBudget(pool: String, budget: Int)
    }

    static let maxModels = 8
    static let maxModelBytes = 128
    static let maxInstructionsBytes = 4096

    private let configFile: URL
    private let loader: ConfigLoader
    private let setPoolBudget: @Sendable (String, Int) async throws -> Void
    /// The pools a budget may be set for (`SlotMonitor.poolNames`: `xcode`, `vm` and every pool in the store).
    private let knownPools: @Sendable () async -> Set<String>
    private let probes: Probes
    private let publish: @Sendable (HostSettings) async -> Void
    private var resolving: Task<Void, Never>?

    init(
        configFile: URL, loader: ConfigLoader, setPoolBudget: @escaping @Sendable (String, Int) async throws -> Void,
        knownPools: @escaping @Sendable () async -> Set<String>, probes: Probes = .none, publish: @escaping @Sendable (HostSettings) async -> Void
    ) {
        self.configFile = configFile
        self.loader = loader
        self.setPoolBudget = setPoolBudget
        self.knownPools = knownPools
        self.probes = probes
        self.publish = publish
    }

    /// The settings as the global config and the probes say now.
    func current() async -> HostSettings {
        let config = loader.load(repositoryRoot: nil).config
        return HostSettings(
            autoName: HostSettings.AutoName(
                enabled: config.autoName.enabled, model: config.autoName.models, instructions: config.autoName.instructions,
                references: config.autoName.references.map(\.pattern)
            ),
            xcslotShims: config.xcslot.shims, userShimsInstalled: await probes.userShimsInstalled(),
            appleModelAvailable: await probes.appleModelAvailable(),
            binaryPaths: Self.binaryPaths(config)
        )
    }

    /// The configured `<provider>.binaryPath`s, the set ones only.
    static func binaryPaths(_ config: ResolvedConfig) -> [ProviderID: String] {
        var paths: [ProviderID: String] = [:]
        for provider in HostSettingKey.binaryPathProviders {
            if let path = configuredBinaryPath(provider, in: config), !path.isEmpty { paths[provider] = path }
        }
        return paths
    }

    /// The config field behind `<provider>.binaryPath`.
    private static func configuredBinaryPath(_ provider: ProviderID, in config: ResolvedConfig) -> String? {
        switch provider {
        case .claude: config.claudeBinaryPath
        case .codex: config.codexBinaryPath
        default: nil
        }
    }

    /// Resolves and publishes (the store publishes `host.settings` only on change). Chained: a call returns once its own
    /// resolve, started after every earlier one finished, was published.
    func refresh() async {
        let previous = resolving
        let task = Task {
            await previous?.value
            await publish(await current())
        }
        resolving = task
        await task.value
    }

    /// Validates, writes, then refreshes. `invalidRequest` for an unknown key or pool, or a bad value (nothing written);
    /// `configFileInvalid` when `config.json` can't be edited (untouched); `internalError` for I/O.
    func set(_ params: HostSettingParams) async throws(ProtocolError) {
        let references = loader.loadWithTrust(repositoryRoot: nil, approvedHash: nil).layers.global?.sessions?.autoName?.references ?? []
        let edit = try Self.edit(for: params, existingReferences: references)
        switch edit {
        case let .config(keyPath, value):
            let file = configFile
            do {
                // A fresh global config is private (it can hold remote and account settings); an existing one keeps its mode.
                try GlobalConfigWrites.run { try ConfigFileEditor.apply(file: file, keyPath: keyPath, value: value, newFileMode: 0o600) }
            } catch let error as ConfigFileEditor.EditError {
                throw SessionManager.protocolError(error, file: file)
            } catch {
                throw ProtocolError(code: .internalError, message: "Couldn't write \(file.lastPathComponent): \(error)")
            }
        case let .poolBudget(pool, budget):
            guard await knownPools().contains(pool) else { throw ProtocolError(code: .invalidRequest, message: "No pool \(pool)") }
            do {
                try await setPoolBudget(pool, budget)
            } catch SlotError.invalidConfig(let reason) {
                throw ProtocolError(code: .configFileInvalid, message: "xcslot config.json can't be updated: \(reason)")
            } catch {
                throw ProtocolError(code: .internalError, message: "Couldn't write the \(pool) budget: \(error)")
            }
        }
        await refresh()
    }

    // MARK: Validation

    /// Pure: the change `params` asks for, or `invalidRequest`. `existingReferences` = the global layer's, whose `label`
    /// and `resolve` stay with a pattern that is kept.
    static func edit(for params: HostSettingParams, existingReferences: [ReferenceConfig] = []) throws(ProtocolError) -> Edit {
        let key = params.key
        switch (key, params.value) {
        case (HostSettingKey.autoNameEnabled, .bool(let value)):
            return .config(["sessions", "autoName", "enabled"], .bool(value))
        case (HostSettingKey.autoNameModel, .string(let model)):
            return .config(["sessions", "autoName", "model"], .string(try validModel(model)))
        case (HostSettingKey.autoNameModel, .strings(let models)):
            guard !models.isEmpty else { throw invalid("\(key) needs at least one model") }
            guard models.count <= maxModels else { throw invalid("\(key) takes at most \(maxModels) models") }
            let checked = try models.map { model throws(ProtocolError) in try validModel(model) }
            return .config(["sessions", "autoName", "model"], checked.count == 1 ? .string(checked[0]) : .array(checked.map { .string($0) }))
        case (HostSettingKey.autoNameInstructions, .string(let text)):
            guard text.utf8.count <= maxInstructionsBytes else { throw invalid("\(key) is over \(maxInstructionsBytes) bytes") }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return .config(["sessions", "autoName", "instructions"], trimmed.isEmpty ? nil : .string(text))
        case (HostSettingKey.autoNameInstructions, .unset):
            return .config(["sessions", "autoName", "instructions"], nil)
        case (HostSettingKey.autoNameReferences, .strings(let patterns)):
            return .config(["sessions", "autoName", "references"], .array(try references(patterns, existing: existingReferences)))
        case (HostSettingKey.xcslotShims, .bool(let value)):
            return .config(["xcslot", "shims"], .bool(value))
        case (_, .string(let path)) where binaryPathProvider(of: key) != nil:
            return .config([binaryPathProvider(of: key)?.rawValue ?? "", "binaryPath"], try validBinaryPath(path, key: key).map { .string($0) })
        case (_, .unset) where binaryPathProvider(of: key) != nil:
            return .config([binaryPathProvider(of: key)?.rawValue ?? "", "binaryPath"], nil)
        default:
            guard let pool = HostSettingKey.pool(fromBudgetKey: key) else {
                if knownKeys.contains(key) { throw invalid("\(key) doesn't take \(describe(params.value))") }
                throw invalid("\(key) isn't a host setting")
            }
            guard PoolConfig.isValidPoolName(pool) else { throw invalid("\(pool) isn't a valid pool name") }
            guard case .int(let budget) = params.value else { throw invalid("\(key) takes a number") }
            guard (1...PoolConfig.maxBudget).contains(budget) else { throw invalid("\(key) must be 1...\(PoolConfig.maxBudget)") }
            return .poolBudget(pool: pool, budget: budget)
        }
    }

    private static let knownKeys: Set<String> = Set([
        HostSettingKey.autoNameEnabled, HostSettingKey.autoNameModel, HostSettingKey.autoNameInstructions,
        HostSettingKey.autoNameReferences, HostSettingKey.xcslotShims,
    ]).union(HostSettingKey.binaryPathProviders.map(HostSettingKey.binaryPath))

    /// The provider whose binary path `key` names (`HostSettingKey.binaryPathProviders`), else nil.
    static func binaryPathProvider(of key: String) -> ProviderID? {
        HostSettingKey.binaryPathProviders.first { HostSettingKey.binaryPath($0) == key }
    }

    /// Whether `key` names a provider's binary path (a change re-checks the providers, #457).
    static func isBinaryPathKey(_ key: String) -> Bool { binaryPathProvider(of: key) != nil }

    /// A binary path as written (#457): trimmed; blank removes it (nil); else absolute or `~`-relative, at most
    /// `maxBinaryPathBytes`, no control characters.
    private static func validBinaryPath(_ path: String, key: String) throws(ProtocolError) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.utf8.count <= maxBinaryPathBytes else { throw invalid("\(key) is over \(maxBinaryPathBytes) bytes") }
        guard !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw invalid("\(key) can't contain control characters")
        }
        guard trimmed.hasPrefix("/") || trimmed == "~" || trimmed.hasPrefix("~/") else {
            throw invalid("\(key) must be an absolute path or start with ~/")
        }
        return trimmed
    }

    static let maxBinaryPathBytes = 1024

    private static func invalid(_ message: String) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: message)
    }

    private static func describe(_ value: HostSettingValue) -> String {
        switch value {
        case .bool: "a boolean"
        case .int: "a number"
        case .string: "a string"
        case .strings: "a list"
        case .unset: "unset"
        }
    }

    /// Trimmed, non-empty, short, no control characters, no leading `-` (a model id could be read as an option).
    private static func validModel(_ model: String) throws(ProtocolError) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw invalid("A model name can't be empty") }
        guard !trimmed.hasPrefix("-") else { throw invalid("Model \"\(trimmed.prefix(32))\" can't start with -") }
        guard trimmed.utf8.count <= maxModelBytes, !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw invalid("Model \"\(trimmed.prefix(32))\" isn't a valid name")
        }
        return trimmed
    }

    /// `{pattern, label?, resolve?}` per pattern, each checked as `ConfigLoader` does (ICU compiles it, `(?<id>…)` group);
    /// an existing entry with the same pattern keeps its `label` and `resolve`.
    private static func references(_ patterns: [String], existing: [ReferenceConfig]) throws(ProtocolError) -> [ConfigFileEditor.JSONValue] {
        guard patterns.count <= ConfigLoader.maxReferences else { throw invalid("At most \(ConfigLoader.maxReferences) references") }
        var values: [ConfigFileEditor.JSONValue] = []
        for pattern in patterns {
            guard !pattern.isEmpty, (try? NSRegularExpression(pattern: pattern)) != nil else { throw invalid("Invalid pattern \"\(pattern)\"") }
            guard pattern.contains("(?<id>") else { throw invalid("Pattern \"\(pattern)\" needs an (?<id>…) group") }
            var members: [(String, ConfigFileEditor.JSONValue)] = [("pattern", .string(pattern))]
            if let kept = existing.first(where: { $0.pattern == pattern }) {
                if let label = kept.label { members.append(("label", .string(label))) }
                if let resolve = kept.resolve { members.append(("resolve", .array(resolve.map { .string($0) }))) }
            }
            values.append(.object(members))
        }
        return values
    }
}
