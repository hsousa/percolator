import Foundation
@testable import PercolatorProtocol

/// Version 199's message field pins (#1392): 198's plus `TerminalInfo` (first pinned here) with `program`.
extension WireSurfaceTests {
    static let messageFieldSurfaces199: [String: [String]] = messageFieldSurfaces198.merging([
        "TerminalInfo": [
            "command", "createdAt", "cwd", "exitCode", "id", "name", "preset", "program", "restoredAt", "signal", "state",
        ],
    ]) { _, added in added }

    /// The keys of 199's new or changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields199() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let full = TerminalInfo(
            id: terminal, name: "n", command: "make", cwd: "/", state: .exited, exitCode: 1, signal: 9,
            createdAt: Date(timeIntervalSince1970: 0), preset: "p", restoredAt: Date(timeIntervalSince1970: 0), program: ["make"]
        )
        return ["TerminalInfo": try keys(full)]
    }
}
