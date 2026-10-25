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

    /// A fake `claude` for the Tasks tab: the first prompt starts a subagent (finished) and a background command (running, with an
    /// output file); a `stop_task` request on stdin kills the command. `claude.binaryPath` is global-only, so it goes in `config.json`.
    func installTasksFakeClaude() throws {
        let tasks = daemon.home.appending(path: "tasks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
        let output = tasks.appending(path: "cmd1.output")
        try "building...\nstep two done\n".write(to: output, atomically: true, encoding: .utf8)
        let end = Int(Date().timeIntervalSince1970 * 1000)
        let turn = daemon.home.appending(path: "tasks-turn.jsonl")
        try #"""
        {"type":"system","subtype":"init","cwd":"/work/project","session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"auto"}
        {"type":"assistant","message":{"id":"msg_main","role":"assistant","content":[{"type":"tool_use","id":"toolu_sub","name":"Agent","input":{"description":"Review the diff","subagent_type":"code-reviewer"}}]},"parent_tool_use_id":null}
        {"type":"system","subtype":"task_started","task_id":"sub1","run_id":"r-sub","tool_use_id":"toolu_sub","description":"Review the diff","is_backgrounded":false,"task_type":"local_agent","subagent_type":"code-reviewer","prompt":"Review the staged diff and report problems."}
        {"type":"assistant","message":{"id":"msg_sub","role":"assistant","content":[{"type":"text","text":"Looking at the diff now."}]},"parent_tool_use_id":"toolu_sub"}
        {"type":"system","subtype":"task_progress","task_id":"sub1","run_id":"r-sub","tool_use_id":"toolu_sub","usage":{"total_tokens":2100,"tool_uses":2,"duration_ms":900},"last_tool_name":"Read"}
        {"type":"system","subtype":"task_updated","task_id":"sub1","run_id":"r-sub","patch":{"status":"completed","end_time":\#(end)}}
        {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_sub","content":"No problems found.","is_error":false}]},"parent_tool_use_id":null}
        {"type":"system","subtype":"task_started","task_id":"cmd1","run_id":"r-cmd","tool_use_id":"toolu_cmd","description":"Run the build","is_backgrounded":true,"task_type":"local_bash"}
        {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_cmd","content":"Command running in background with ID: cmd1. Output is being written to: \#(output.path). You will be notified when it completes.","is_error":false}]},"parent_tool_use_id":null,"tool_use_result":{"backgroundTaskId":"cmd1"}}
        {"type":"result","subtype":"success","is_error":false,"result":"Started the build.","duration_ms":1,"total_cost_usd":0}

        """#.write(to: turn, atomically: true, encoding: .utf8)
        let script = daemon.home.appending(path: "fake-claude-tasks")
        try #"""
        #!/bin/zsh -f
        IFS= read -r input || exit 0
        cat \#(turn.path)
        while IFS= read -r line; do
          if [[ $line == *'"stop_task"'* ]]; then
            print -r -- '{"type":"system","subtype":"task_updated","task_id":"cmd1","run_id":"r-cmd","patch":{"status":"killed","end_time":'$(( $(date +%s) * 1000 ))'}}'
            print -r -- '{"type":"system","subtype":"task_notification","task_id":"cmd1","run_id":"r-cmd","tool_use_id":"toolu_cmd","status":"stopped","summary":"Run the build"}'
          fi
        done

        """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try #"{"claude":{"binaryPath":"\#(script.path)"}}"#.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// A fake `claude` that records every launch's arguments, one line each, in `<home>/launches.log` and answers its prompt
    /// with `First turn.` when started with `--session-id` and with `Resumed turn.` when started with `--resume`.
    /// `claude.binaryPath` is global-only, so it goes in `config.json`.
    func installResumeFakeClaude() throws {
        for (name, text) in [("first", "First turn."), ("resumed", "Resumed turn.")] {
            try """
            {"type":"system","subtype":"init","cwd":"/work/project","session_id":"@ID@","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"auto"}
            {"type":"assistant","message":{"id":"msg_\(name)","role":"assistant","content":[{"type":"text","text":"\(text)"}]},"parent_tool_use_id":null}
            {"type":"result","subtype":"success","is_error":false,"result":"\(text)","duration_ms":1,"total_cost_usd":0}

            """.write(to: daemon.home.appending(path: "\(name)-turn.jsonl"), atomically: true, encoding: .utf8)
        }
        let script = daemon.home.appending(path: "fake-claude-resume")
        try """
        #!/bin/zsh -f
        print -r -- "$*" >> \(daemon.home.appending(path: "launches.log").path)
        IFS= read -r input || exit 0
        args=("$@")
        for i in {1..$#args}; do
          if [[ $args[i] == --session-id || $args[i] == --resume ]]; then id=$args[i+1]; fi
        done
        turn=\(daemon.home.appending(path: "first-turn.jsonl").path)
        if [[ " $* " == *" --resume "* ]]; then turn=\(daemon.home.appending(path: "resumed-turn.jsonl").path); fi
        # Like the real CLI: the conversation is recorded in <config dir>/projects/<working directory, non-alphanumerics as ->/<id>.jsonl.
        cwd=${PWD:A}
        folder=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/${cwd//[^A-Za-z0-9]/-}
        mkdir -p $folder
        sed "s/@ID@/$id/" $turn | tee -a $folder/$id.jsonl
        while IFS= read -r input; do :; done

        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try #"{"claude":{"binaryPath":"\#(script.path)"}}"#.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// The arguments of each launch of the resume fake `claude`, oldest first.
    func resumeFakeClaudeLaunches() -> [String] {
        ((try? String(contentsOf: daemon.home.appending(path: "launches.log"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    /// A fake `claude` whose first turn writes a todo list and a long answer ending in `THE-END-MARKER`, so the transcript
    /// overflows its pane and the todo strip sits under it.
    func installTodoFakeClaude() throws {
        let filler = (1...40).map { "Paragraph \($0) of the answer." }.joined(separator: "\\n\\n")
        let turn = daemon.home.appending(path: "todo-turn.jsonl")
        try #"""
        {"type":"system","subtype":"init","cwd":"/work/project","session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"auto"}
        {"type":"assistant","message":{"id":"msg_todo","role":"assistant","content":[{"type":"tool_use","id":"toolu_todo","name":"TodoWrite","input":{"todos":[{"content":"First step","status":"completed","activeForm":"Doing the first step"},{"content":"Second step","status":"completed","activeForm":"Doing the second step"},{"content":"Third step","status":"completed","activeForm":"Doing the third step"}]}}]},"parent_tool_use_id":null}
        {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_todo","content":"ok","is_error":false}]},"parent_tool_use_id":null}
        {"type":"assistant","message":{"id":"msg_long","role":"assistant","content":[{"type":"text","text":"\#(filler)"}]},"parent_tool_use_id":null}
        {"type":"assistant","message":{"id":"msg_end","role":"assistant","content":[{"type":"text","text":"THE-END-MARKER"}]},"parent_tool_use_id":null}
        {"type":"result","subtype":"success","is_error":false,"result":"Done.","duration_ms":1,"total_cost_usd":0}

        """#.write(to: turn, atomically: true, encoding: .utf8)
        let script = daemon.home.appending(path: "fake-claude-todo")
        try "#!/bin/zsh -f\nIFS= read -r input || exit 0\ncat \(turn.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try #"{"claude":{"binaryPath":"\#(script.path)"}}"#.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// The browser finishes the sign-in: the fake `claude auth login` exits 0.
    func finishBrowserLogin() throws {
        try Data().write(to: daemon.home.appending(path: "login-callback"))
    }
}
