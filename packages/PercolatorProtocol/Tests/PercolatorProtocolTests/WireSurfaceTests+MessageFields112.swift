import Foundation
@testable import PercolatorProtocol

/// Version 112's message field pins (#824): 108's plus the slash command usage types.
extension WireSurfaceTests {
    static let messageFieldSurfaces112: [String: [String]] = messageFieldSurfaces108.merging([
        "SlashCommandUse": ["at", "score"],
        "SlashCommandUsedParams": ["name", "provider"],
        "ProviderSlashCommandUsage": ["provider", "usage"],
    ]) { _, added in added }

    /// The keys of 112's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields112() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let use = SlashCommandUse(score: 1, at: Date(timeIntervalSince1970: 0))
        return try [
            "SlashCommandUse": keys(use),
            "SlashCommandUsedParams": keys(SlashCommandUsedParams(provider: .claude, name: "review")),
            "ProviderSlashCommandUsage": keys(ProviderSlashCommandUsage(provider: .claude, usage: ["review": use])),
        ]
    }
}
