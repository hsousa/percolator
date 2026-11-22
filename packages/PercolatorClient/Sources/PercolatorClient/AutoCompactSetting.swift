import Foundation
import PercolatorProtocol

/// The compaction rows (#911): `agent.autoCompactAfter` (the context size at which a finished turn queues a compaction,
/// 0 = off) and `agent.idleCompaction`, at project level (`init(project:)`, with scope) and host level (`init(host:)`).
public struct AutoCompactSetting: Equatable, Sendable {
    public struct Option: Equatable, Sendable, Hashable {
        /// Context tokens; 0 = off.
        public let tokens: Int
        public let title: String
    }

    /// Off and the round sizes inside `AutoCompactRules.range`.
    public static let presets: [Int] = [0, 200_000, 400_000, 600_000, 800_000, 1_000_000]

    public static func title(tokens: Int) -> String {
        tokens == 0 ? String(localized: "Off") : TokenCountText.compact(tokens)
    }

    /// The threshold in force, as the daemon applies it (built-in 400k when nothing sets one).
    public let tokens: Int
    /// Whether idle compaction (before the prompt cache expires) is on.
    public let idleCompaction: Bool
    let settings: ProjectSettings?

    public init(project: Project) {
        settings = project.settings
        tokens = project.settings?[.autoCompactAfter].effective?.intValue ?? AutoCompactRules.builtInDefault
        idleCompaction = project.settings?[.idleCompaction].effective?.boolValue ?? true
    }

    public init(host: HostSettings?) {
        settings = nil
        tokens = host?.autoCompactAfter ?? AutoCompactRules.builtInDefault
        idleCompaction = host?.idleCompaction ?? true
    }

    /// The picker's entries: the presets, plus the applied value when it is none of them (a hand-edited or newer one).
    public var options: [Option] {
        var sizes = Self.presets
        if !sizes.contains(tokens) { sizes.append(tokens); sizes.sort() }
        return sizes.map { Option(tokens: $0, title: Self.title(tokens: $0)) }
    }

    /// The threshold pick's project edit (User scope); nil when it is already what applies.
    public func write(tokens value: Int) -> SettingWrite? {
        guard AutoCompactRules.isValid(value) else { return nil }
        return SettingWrite.edit(.int(value), key: .autoCompactAfter, in: settings)
    }

    /// The idle toggle's project edit (User scope); nil when it is already what applies.
    public func write(idleCompaction value: Bool) -> SettingWrite? {
        SettingWrite.edit(.bool(value), key: .idleCompaction, in: settings)
    }
}
