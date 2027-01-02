import Foundation
import PercolatorProtocol

/// The shape of a config file, for reporting keys the decoder would silently drop. Tables come from each config struct's
/// `CodingKeys` (`ConfigTable`), so the known keys are exactly the ones decoding reads.
indirect enum ConfigSchema: Sendable {
    /// A scalar, an array of scalars, or a value checked elsewhere.
    case value
    /// An object whose keys the person names (env var names, folders): any key is fine.
    case userKeyed
    /// An object with fixed keys.
    case table([String: ConfigSchema])
    /// An array whose elements have this shape.
    case list(ConfigSchema)

    /// `appearance.icon` (`ProjectIcon`, Protocol, private `CodingKeys`); pinned by `ConfigIssuesTests.everyEncodedKeyIsKnownPerTable`.
    static let icon = ConfigSchema.table(["symbol": .value, "emoji": .value, "image": .value])

    /// Key paths in `json` (a `JSONSerialization` value) this shape doesn't know, depth-first, keys sorted per table:
    /// `sessions.colour`, `terminals[0].cmd`. `skipping` = key paths not checked (already reported another way).
    func unknownKeys(in json: Any, path: String = "", skipping: Set<String> = []) -> [String] {
        switch self {
        case .value, .userKeyed:
            return []
        case .table(let keys):
            guard let object = json as? [String: Any] else { return [] }
            var found: [String] = []
            for (key, child) in object.sorted(by: { $0.key < $1.key }) {
                let keyPath = path.isEmpty ? key : "\(path).\(key)"
                guard let schema = keys[key] else {
                    found.append(keyPath)
                    continue
                }
                if !skipping.contains(keyPath) { found += schema.unknownKeys(in: child, path: keyPath, skipping: skipping) }
            }
            return found
        case .list(let element):
            guard let array = json as? [Any] else { return [] }
            return array.enumerated().flatMap { index, item in
                element.unknownKeys(in: item, path: "\(path)[\(index)]", skipping: skipping)
            }
        }
    }
}

/// A config struct whose keys are its `CodingKeys` (the decoder's keys); `schema(of:)` is an exhaustive switch, so a new
/// key can't be added without saying what it holds.
protocol ConfigTable {
    associatedtype Key: CodingKey & CaseIterable
    static func schema(of key: Key) -> ConfigSchema
}

extension ConfigTable {
    static var schema: ConfigSchema {
        .table(Dictionary(uniqueKeysWithValues: Key.allCases.map { ($0.stringValue, schema(of: $0)) }))
    }
}

extension PercolatorConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .version: .value
        case .sessions: SessionsConfig.schema
        case .worktrees: WorktreesConfig.schema
        case .agent: AgentConfig.schema
        case .terminals: .list(TerminalConfig.schema)
        case .env: .userKeyed
        case .appearance: AppearanceConfig.schema
        case .claude: ClaudeConfig.schema
        case .codex: CodexConfig.schema
        case .remote: RemoteConfig.schema
        case .linkPreviews: LinkPreviewsConfig.schema
        case .xcslot: XcslotConfig.schema
        case .attachments: AttachmentsConfig.schema
        case .disk: DiskConfig.schema
        // Never an unknown key: a retired one (#1240) is accepted with any value, the live ones are checked by `ConfigLoader`.
        case .browser: .userKeyed
        case .host: HostConfig.schema
        case .push: PushConfig.schema
        case .uiTests: UITestsConfig.schema
        case .simulators: SimulatorsConfig.schema
        // Panel names, each value checked by `ConfigLoader` (`panelsIssues`).
        case .panels: .userKeyed
        case .mergeQueue: MergeQueueConfig.schema
        case .landing: LandingConfig.schema
        }
    }
}

extension MergeQueueConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .verify, .landed, .updateProjectFolder: .value
        }
    }
}

extension LandingConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .method, .when: .value
        }
    }
}

extension DiskConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .disposable: .list(DisposableRule.schema)
        case .lowSpace, .idleBuildHours, .buildLimit: .value
        }
    }
}

extension DisposableRule: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .glob, .keep, .olderThanDays: .value
        }
    }
}

extension HostConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .name, .keepAwake: .value
        }
    }
}

extension PushConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .relays, .awayAfterMinutes, .lockCountsAsAway: .value
        }
    }
}

extension SimulatorsConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        // Service ids, checked by `ConfigLoader` (an unknown one is reported as such, not as an unknown key).
        case .services: .userKeyed
        case .muteDuringTests: .value
        }
    }
}

extension UITestsConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .vm, .screen: .value
        }
    }
}

extension SessionsConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .defaultWorkspace, .spawnBudget, .planApproval, .maxLiveChildren, .issuePrompt: .value
        case .autoName: AutoNameConfig.schema
        }
    }
}

extension AutoNameConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .enabled, .model, .instructions, .retitleTurns: .value
        case .references: .list(ReferenceConfig.schema)
        }
    }
}

extension ReferenceConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .pattern, .label, .resolve: .value
        }
    }
}

extension WorktreesConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .directory, .baseRef, .branchPrefix: .value
        case .reuse: WorktreeReuseConfig.schema
        case .setup: WorktreeSetupConfig.schema
        case .teardown: WorktreeTeardownConfig.schema
        }
    }
}

extension WorktreeSetupConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .copy, .link, .command, .wait: .value
        }
    }
}

extension WorktreeTeardownConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .command: .value
        }
    }
}

extension WorktreeReuseConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .enabled, .maxFree, .idleDays, .wipe: .value
        }
    }
}

extension AgentConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .model, .effort, .permissionMode, .appendSystemPrompt, .idleTimeoutSeconds, .idleCompaction, .autoCompactAfter, .autoResumeOnLimit,
             .historyAccess: .value
        case .env: .userKeyed
        }
    }
}

extension TerminalConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .name, .command: .value
        }
    }
}

extension AppearanceConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .tint: .value
        case .icon: ConfigSchema.icon
        }
    }
}

extension ClaudeConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .binaryPath, .model, .effort, .permissionMode: .value
        case .settings: .userKeyed
        }
    }
}

extension CodexConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .binaryPath, .allowUntestedVersion, .model, .effort, .permissionMode: .value
        }
    }
}

extension RemoteConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .enabled, .bind, .port, .invitationOnly, .networks: .value
        }
    }
}

extension LinkPreviewsConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .generic, .ghBinaryPath: .value
        }
    }
}

extension XcslotConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .shims, .simIsolation, .simIdleShutdownMinutes, .simBootCap: .value
        }
    }
}

extension AttachmentsConfig: ConfigTable {
    static func schema(of key: CodingKeys) -> ConfigSchema {
        switch key {
        case .imageSize: .value
        }
    }
}
