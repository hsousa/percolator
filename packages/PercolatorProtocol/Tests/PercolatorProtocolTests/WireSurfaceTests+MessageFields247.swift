import Foundation
import Testing
@testable import PercolatorProtocol

/// Version 247's message field pins (#1583): 246's plus emoji icons and a space's colour as `#RRGGBB`.
extension WireSurfaceTests {
    static let messageFieldSurfaces247: [String: [String]] = messageFieldSurfaces246.merging([
        "ProjectIcon": ["emoji", "image", "symbol"],
        "ResolvedProjectIcon": ["emoji", "image", "symbol", "token"],
        "SpaceColor": ["#112233", "blue", "gray", "green", "pink", "purple", "teal"],
        "SpaceIcon": ["emoji", "letter", "symbol"],
    ]) { $1 }

    /// The keys of 247's changed types, every kind (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields247() throws -> [String: [String]] {
        func keys(_ values: [some Encodable]) throws -> [String] {
            try Set(values.flatMap { value in
                (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any] ?? [:]).keys
            }).sorted()
        }
        return try [
            "ProjectIcon": keys([ProjectIcon.symbol("s"), .image("i"), .emoji("🚀")]),
            "ResolvedProjectIcon": keys([ResolvedProjectIcon.symbol("s"), .image(path: "i", token: "t"), .emoji("🚀")]),
            "SpaceColor": (SpaceColor.named + [#require(SpaceColor(hex: "#112233"))]).map(\.wireValue).sorted(),
            "SpaceIcon": keys([SpaceIcon.letter, .symbol("s"), .emoji("🚀")]),
        ]
    }
}
