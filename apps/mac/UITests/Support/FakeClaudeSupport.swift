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

    /// A fake `claude` for browser sign-in, shaped like the real CLI without a terminal: `auth login` prints the link on
    /// one line and the paste prompt at once (no newline), then finishes (exit 0) when the test touches `login-callback`
    /// in the daemon's home (`finishBrowserLogin`) or when `good-code` is pasted; any other code prints `Invalid code.`
    /// and asks again. `auth status` reports `ui@example.com`.
    func installLoginFakeClaude() throws {
        let callback = daemon.home.appending(path: "login-callback")
        let script = daemon.home.appending(path: "fake-claude-login")
        try """
        #!/bin/zsh -f
        if [[ $1 == auth && $2 == login ]]; then
          print -r -- "Opening browser to sign in…"
          print -r -- "If the browser didn't open, visit: https://claude.ai/oauth/authorize?code=true&state=ui-test"
          print -rn -- "Paste code here if prompted > "
          while true; do
            if [[ -e \(callback.path) ]]; then
              print -r -- ""
              print -r -- "Login successful."
              exit 0
            fi
            if IFS= read -t 0.1 -r code; then
              if [[ $code == good-code ]]; then
                print -r -- "Login successful."
                exit 0
              fi
              print -r -- "Invalid code."
              print -rn -- "Paste code here if prompted > "
            fi
          done
        fi
        if [[ $1 == auth && $2 == status ]]; then
          print -r -- '{"loggedIn": true, "email": "ui@example.com"}'
          exit 0
        fi
        exit 1
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try #"{"claude":{"binaryPath":"\#(script.path)"}}"#.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// The browser finishes the sign-in: the fake `claude auth login` exits 0.
    func finishBrowserLogin() throws {
        try Data().write(to: daemon.home.appending(path: "login-callback"))
    }
}
