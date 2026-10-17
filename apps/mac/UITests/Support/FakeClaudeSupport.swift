import XCTest

extension PercolatorUITestCase {
    /// The recorded text turn (`Hello from Claude.`) replayed by a fake `claude` (reads one stdin line, prints the turn, idles).
    /// `claude.binaryPath` is global-only, so it goes in the daemon home's `config.json`.
    func installRecordedFakeClaude() throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/text-turn.jsonl")
        let turn = daemon.home.appending(path: "turn.jsonl")
        try FileManager.default.copyItem(at: fixture, to: turn)
        let script = daemon.home.appending(path: "fake-claude")
        try "#!/bin/zsh -f\nIFS= read -r input || exit 0\ncat \(turn.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try #"{"claude":{"binaryPath":"\#(script.path)"}}"#.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }
}
