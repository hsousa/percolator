import Foundation

/// `agent.historyAccess` (#1150, ADR 0037, global only): what agents' `history_search`/`history_read` reach.
public enum HistoryAccess: String, Codable, Sendable, CaseIterable {
    /// Every session of every project on this host.
    case host
    /// The calling agent's own project.
    case project
    /// Nothing: both tools are refused.
    case off
}

/// `agent.historyAccess` as a config file holds it: never fails the layer (a value that isn't a `HistoryAccess` reads as
/// `off` and is reported).
public struct HistoryAccessSetting: Codable, Sendable, Equatable {
    /// Nil: the file held something else.
    public var value: HistoryAccess?

    public init(_ value: HistoryAccess?) { self.value = value }

    public init(from decoder: any Decoder) throws {
        value = try? decoder.singleValueContainer().decode(HistoryAccess.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value?.rawValue ?? HistoryAccess.off.rawValue)
    }

    /// What applies: a mistaken value is `off`.
    var effective: HistoryAccess { value ?? .off }
}
