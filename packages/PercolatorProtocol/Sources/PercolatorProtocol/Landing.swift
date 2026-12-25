import Foundation

/// How a project's finished work lands (`landing.method`, ADR 0065, 239). Unset, the first landing asks the person.
public enum LandingMethod: String, Codable, Hashable, Sendable, CaseIterable {
    /// Percolator's merge queue checks and pushes it.
    case queue
    /// The agent opens a pull request with its own tools and hands over the link.
    case pullRequest
    /// The agent stops at a finished branch: the person lands it.
    case leave = "none"

    /// A config file's value; nil for a blank one. One this version doesn't know leaves the work to the person: never a push
    /// nobody chose.
    public init?(setting: String) {
        let text = setting.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        self = Self(rawValue: text) ?? .leave
    }
}

/// When an agent lands its work (`landing.when`, ADR 0065, 239).
public enum LandingMoment: String, Codable, Hashable, Sendable, CaseIterable {
    /// When the person asks for it (the default, and what an unknown value reads as).
    case asked
    /// Once the work is finished and checked, without being asked.
    case finished

    public init?(setting: String) {
        let text = setting.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        self = Self(rawValue: text) ?? .asked
    }
}
