import Foundation

/// How often one slash command runs on a host (#824): `score` is its decayed run count as of `at` (each run adds 1, the
/// count halves every `halfLife`), so a recent habit outranks an old one. The composer ranks its popover by it. A
/// negative or non-finite score fails to decode. Added in 112.
public struct SlashCommandUse: Codable, Hashable, Sendable {
    public static let halfLife: TimeInterval = 14 * 86_400

    public var score: Double
    public var at: Date

    public init(score: Double, at: Date) {
        self.score = score
        self.at = at
    }

    /// The score decayed to `now`; a `now` before `at` (a clock set back) leaves it as is.
    public func score(at now: Date) -> Double {
        score * pow(0.5, max(0, now.timeIntervalSince(at)) / Self.halfLife)
    }

    /// One more run at `now`: the decayed score plus 1, stamped `now` (`previous` nil = the first run).
    public static func recorded(_ previous: SlashCommandUse?, at now: Date) -> SlashCommandUse {
        SlashCommandUse(score: (previous?.score(at: now) ?? 0) + 1, at: now)
    }

    private enum CodingKeys: String, CodingKey { case score, at }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let score = try container.decode(Double.self, forKey: .score)
        guard score.isFinite, score >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .score, in: container, debugDescription: "score must be finite and >= 0")
        }
        self.score = score
        at = try container.decode(Date.self, forKey: .at)
    }
}

/// `slashCommands.used`: the person ran `name` (a native composer command or one of `provider`'s); answered
/// `.accepted`, the new figures arrive on the `slashCommandUsage` event. Added in 112 (#824).
public struct SlashCommandUsedParams: Codable, Hashable, Sendable {
    public var provider: ProviderID
    public var name: String

    public init(provider: ProviderID, name: String) {
        self.provider = provider
        self.name = name
    }
}

/// The `slashCommandUsage` event's payload: one provider's whole usage map (replaces the client's). Added in 112 (#824).
struct ProviderSlashCommandUsage: Codable, Hashable, Sendable {
    var provider: ProviderID
    var usage: [String: SlashCommandUse]

    var event: Event { .slashCommandUsageUpdated(provider: provider, usage: usage) }

    private enum CodingKeys: String, CodingKey { case provider, usage }

    init(provider: ProviderID, usage: [String: SlashCommandUse]) {
        self.provider = provider
        self.usage = usage
    }

    /// Lossy: a bad entry (or a usage that is no map) drops itself only.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decode(ProviderID.self, forKey: .provider)
        usage = SlashCommandUsageCoding.entries((try? container.decode([String: LossyElement<SlashCommandUse>].self, forKey: .usage)) ?? [:])
    }
}

enum SlashCommandUsageCoding {
    /// The decoded entries of one provider's map: malformed values and names `SlashCommandList` wouldn't keep dropped.
    static func entries(_ raw: [String: LossyElement<SlashCommandUse>]) -> [String: SlashCommandUse] {
        raw.reduce(into: [:]) { result, entry in
            guard let use = entry.value.value, SlashCommandList.sanitized([entry.key]) == [entry.key] else { return }
            result[entry.key] = use
        }
    }

    /// `Snapshot.slashCommandUsage`, tolerantly: a bad provider or entry drops itself only; a value that is no map reads empty.
    static func snapshot<K: CodingKey>(_ container: KeyedDecodingContainer<K>, forKey key: K) -> [ProviderID: [String: SlashCommandUse]] {
        guard let raw = try? container.decodeIfPresent([String: LossyElement<[String: LossyElement<SlashCommandUse>]>].self, forKey: key)
        else { return [:] }
        return raw.reduce(into: [:]) { result, entry in
            guard let map = entry.value.value else { return }
            let entries = entries(map)
            if !entries.isEmpty { result[ProviderID(rawValue: entry.key)] = entries }
        }
    }
}
