import Foundation
@testable import PercolatorCore

/// Recorded Claude Code output under `Fixtures/claude/` (see `scripts/record-claude-fixture.sh`).
/// Read from the source tree via #filePath; the folder is excluded from the test target.
enum ClaudeFixtures {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/claude", directoryHint: .isDirectory)

    static func url(_ name: String) -> URL {
        directory.appending(path: "\(name).jsonl")
    }

    static func lines(_ name: String) throws -> [Data] {
        try String(contentsOf: url(name), encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { Data($0.utf8) }
    }

    static func decode(_ name: String, mode: ClaudeAdapter.Mode = .stream) throws -> [ProviderOutput] {
        var adapter = ClaudeAdapter(mode: mode)
        return try lines(name).flatMap { adapter.decode($0) }
    }
}
