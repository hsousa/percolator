import XCTest

extension PercolatorUITestCase {
    /// zsh that reads stdin up to the first line that isn't a control request (the daemon asks a new process for its
    /// catalog and settings before the prompt; a scripted `claude` leaves them unanswered), exiting at EOF.
    static let awaitPrompt = #"while IFS= read -r input || exit 0; [[ $input == *'"type":"control_request"'* ]]; do :; done"#

    /// Points the daemon at the fake `claude` (`claude.binaryPath` is global-only, so it goes in the daemon home's
    /// `config.json`). With `isolatingClaudeConfig`, `env.CLAUDE_CONFIG_DIR` is `<home>/claude-config`, so a script that
    /// writes Claude's transcript, and the daemon reading it back, never touch the real `~/.claude` (the agent's `HOME` is
    /// the real one).
    func writeConfig(binary script: URL, isolatingClaudeConfig: Bool = false) throws {
        let env = isolatingClaudeConfig ? #","env":{"CLAUDE_CONFIG_DIR":"\#(claudeConfigDirectory.path)"}"# : ""
        try #"{"claude":{"binaryPath":"\#(script.path)"}\#(TestDaemon.hostToolsOff)\#(TestDaemon.namingOnProvider)\#(env)}"#
            .write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// The Claude config dir `writeConfig(binary:isolatingClaudeConfig:)` sets: inside the test's throwaway home.
    var claudeConfigDirectory: URL { daemon.home.appending(path: "claude-config", directoryHint: .isDirectory) }

    /// The title and branch the fake naming one-shot answers (`namingOneShot`).
    static let generatedTitle = "Fix Keychain Crash"
    static let generatedBranch = "fix-keychain-crash"

    /// Created by the fake naming one-shot as it starts: the daemon asked for a name.
    var namingStartedMarker: URL { daemon.home.appending(path: "naming-started") }
    /// What a gated naming one-shot waits for before it answers (`releaseNaming()`).
    var namingReleaseMarker: URL { daemon.home.appending(path: "naming-release") }

    /// Lets a gated naming one-shot answer.
    func releaseNaming() {
        FileManager.default.createFile(atPath: namingReleaseMarker.path, contents: nil)
    }

    /// zsh for the daemon's naming one-shot (#209): argv has `--output-format` followed by `json` (an agent's is
    /// `stream-json`). It marks that it ran, waits for `namingReleaseMarker` when `gated`, prints Claude's `-p` JSON
    /// answer naming the session `generatedTitle` on `generatedBranch`, and exits 0. Any other launch falls through.
    func namingOneShot(gated: Bool) -> String {
        let wait = gated ? "while [[ ! -e \(namingReleaseMarker.path) ]]; do sleep 0.1; done\n" : ""
        let answer = #"{"is_error":false,"result":"{\"title\":\"\#(Self.generatedTitle)\",\"branch\":\"\#(Self.generatedBranch)\"}"}"#
        return """
        for (( i = 1; i < $#; i++ )); do
        if [[ ${argv[i]} == --output-format && ${argv[i+1]} == json ]]; then
        : > \(namingStartedMarker.path)
        \(wait)print -r -- '\(answer)'
        exit 0
        fi
        done

        """
    }

    /// The recorded text turn (`Hello from Claude.`) replayed by a fake `claude` (reads the prompt, past the daemon's
    /// unanswered control requests, prints the turn, idles). It also answers the daemon's naming one-shot
    /// (`namingOneShot`), which only a daemon with `autoName` runs; `gatedNaming` holds that answer until `releaseNaming()`.
    /// `claude.binaryPath` is global-only, so it goes in the daemon home's `config.json`.
    func installRecordedFakeClaude(gatedNaming: Bool = false) throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/text-turn.jsonl")
        let turn = daemon.home.appending(path: "turn.jsonl")
        try FileManager.default.copyItem(at: fixture, to: turn)
        let script = daemon.home.appending(path: "fake-claude")
        try "#!/bin/zsh -f\n\(namingOneShot(gated: gatedNaming))\(Self.awaitPrompt)\ncat \(turn.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try #"{"claude":{"binaryPath":"\#(script.path)"}\#(TestDaemon.hostToolsOff)\#(TestDaemon.namingOnProvider)}"#.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// A fake `claude` that answers the daemon's control requests, for the status bar. One process serves every turn: it
    /// reads each stdin line, answers a `control_request` by its `request_id` (`initialize`: a two-model catalog;
    /// `get_settings`: the model and effort last set, from argv at first; `set_permission_mode`: the mode), and replays
    /// the recorded text turn on any other line. The turn reports model `claude-sonnet-5-5` (the catalog's Sonnet), a
    /// five-hour window at 21% and a seven-day one at 71% (reset times in the future) and a 1M context window; its
    /// assistant message holds 30,202 context tokens.
    func installControlFakeClaude() throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/text-turn.jsonl")
        var lines = try String(contentsOf: fixture, encoding: .utf8)
            .replacingOccurrences(of: "claude-haiku-5-5", with: "claude-sonnet-5-5")
            .split(separator: "\n").map(String.init)
            .filter { !$0.contains(#""type":"rate_limit_event""#) }
        let now = Int(Date().timeIntervalSince1970)
        let windows = #"{"five_hour":{"utilization":0.21,"resetsAt":\#(now + 7200)},"seven_day":{"utilization":0.71,"resetsAt":\#(now + 3 * 86400)}}"#
        let limit = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"five_hour","isUsingOverage":false,"unifiedWindows":\#(windows)},"session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be"}"#
        lines.insert(limit, at: max(lines.count - 1, 0))
        let turn = daemon.home.appending(path: "control-turn.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: turn, atomically: true, encoding: .utf8)
        let catalog = #"{"models":[{"value":"sonnet","resolvedModel":"claude-sonnet-5-5","displayName":"Sonnet 5.5","description":"Everyday coding","supportedEffortLevels":["low","medium","high","xhigh","max"]},"#
            + #"{"value":"opus","resolvedModel":"claude-opus-5-5","displayName":"Opus 5.5","description":"Hardest problems","supportedEffortLevels":["low","medium","high","xhigh","max"]}],"current_permission_mode":"MODE"}"#
        let script = daemon.home.appending(path: "fake-claude-control")
        try #"""
        #!/bin/zsh -f
        model=""
        effort=""
        mode="default"
        while (( $# )); do
          case "$1" in
            --model=*) model="${1#--model=}" ;;
            --effort) effort="$2"; shift ;;
            --permission-mode) mode="$2"; shift ;;
          esac
          shift
        done
        resolve() {
          case "$1" in
            opus) print -r -- "claude-opus-5-5" ;;
            *) print -r -- "claude-sonnet-5-5" ;;
          esac
        }
        # The value after `key` in the line, up to the next quote (keys in variables, so quotes stay literal).
        field() { local key="\"$1\":\""; local rest=${input#*$key}; print -r -- ${rest%%\"*} }
        while IFS= read -r input; do
          if [[ "$input" == *'"type":"control_request"'* ]]; then
            rid=$(field request_id)
            body="{}"
            case "$input" in
              *'"subtype":"initialize"'*)
                body='\#(catalog)'
                body="${body/MODE/$mode}"
                ;;
              *'"subtype":"get_settings"'*)
                body="{\"applied\":{\"model\":\"$(resolve "$model")\",\"effort\":\"${effort:-high}\"}}"
                ;;
              *'"subtype":"set_model"'*)
                model=$(field model)
                ;;
              *'"subtype":"set_permission_mode"'*)
                mode=$(field mode)
                body="{\"mode\":\"$mode\"}"
                ;;
              *'"subtype":"apply_flag_settings"'*)
                effort=$(field effortLevel)
                ;;
            esac
            print -r -- "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$rid\",\"response\":$body}}"
          else
            cat "\#(turn.path)"
          fi
        done

        """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try #"{"claude":{"binaryPath":"\#(script.path)"}\#(TestDaemon.hostToolsOff)}"#.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// A fake `claude` for browser sign-in, shaped like the real CLI without a terminal: `auth login` first hands its
    /// loopback link to `$BROWSER` (the daemon's capture, so the app's local sign-in gets that link at once and is never
    /// asked for a code) unless `callsBrowser` is false (the daemon then falls back to the printed link after its 3 s
    /// grace and the paste flow), prints the link on one line and the paste prompt at once (no newline), then finishes
    /// (exit 0) when the test touches `login-callback` in the daemon's home (`finishBrowserLogin`) or when `good-code` is
    /// pasted; any other code prints `Invalid code.` and asks again. `auth status` reports `ui@example.com`.
    func installLoginFakeClaude(callsBrowser: Bool = true) throws {
        let callback = daemon.home.appending(path: "login-callback")
        let script = daemon.home.appending(path: "fake-claude-login")
        let loopbackLink = "https://claude.ai/oauth/authorize?code=true&redirect_uri=http%3A%2F%2Flocalhost%3A1%2Fcallback&state=ui-test"
        let browser = callsBrowser ? #"[[ -n ${BROWSER-} ]] && "$BROWSER" "\#(loopbackLink)""# : ":"
        try """
        #!/bin/zsh -f
        if [[ $1 == auth && $2 == login ]]; then
          \(browser)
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
        try #"{"claude":{"binaryPath":"\#(script.path)"}\#(TestDaemon.hostToolsOff)}"#.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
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
        try #"{"claude":{"binaryPath":"\#(script.path)"}\#(TestDaemon.hostToolsOff)}"#.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// A fake `claude` that records every launch's arguments, each ending in U+001E (the system prompt holds newlines), in
    /// `<home>/launches.log` and answers its prompt
    /// with `First turn.` when started with `--session-id` and with `Resumed turn.` when started with `--resume`. Its
    /// transcript goes under `claudeConfigDirectory`. The reply line carries a `timestamp` like the real CLI's (a reply
    /// without one never got its final line, so the transcript offers no Fork on it).
    func installResumeFakeClaude() throws {
        for (name, text) in [("first", "First turn."), ("resumed", "Resumed turn.")] {
            try """
            {"type":"system","subtype":"init","cwd":"/work/project","session_id":"@ID@","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"auto"}
            {"type":"assistant","message":{"id":"msg_\(name)","role":"assistant","content":[{"type":"text","text":"\(text)"}]},"parent_tool_use_id":null,"timestamp":"2026-11-03T10:00:00.000Z"}
            {"type":"result","subtype":"success","is_error":false,"result":"\(text)","duration_ms":1,"total_cost_usd":0}

            """.write(to: daemon.home.appending(path: "\(name)-turn.jsonl"), atomically: true, encoding: .utf8)
        }
        let script = daemon.home.appending(path: "fake-claude-resume")
        try """
        #!/bin/zsh -f
        printf '%s\\036' "$*" >> \(daemon.home.appending(path: "launches.log").path)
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
        try writeConfig(binary: script, isolatingClaudeConfig: true)
    }

    /// What the streaming Markdown fake `claude` waits for before it streams the rest of its reply.
    var streamReleaseMarker: URL { daemon.home.appending(path: "stream-release") }

    /// The recorded text turn with its reply streamed in two deltas (#553): `Streaming **Bold` (half-written bold),
    /// then, once `streamReleaseMarker` exists, ` text** done.`; the final message is `Streaming **Bold text** done.`.
    func installStreamingMarkdownFakeClaude() throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/text-turn.jsonl")
        let lines = try String(contentsOf: fixture, encoding: .utf8).split(separator: "\n").map(String.init)
        let delta = try XCTUnwrap(lines.firstIndex { $0.contains(#""type":"text_delta""#) })
        func replacing(_ line: String, with text: String) -> String { line.replacingOccurrences(of: "Hello from Claude.", with: text) }
        let first = lines[...delta].map { replacing($0, with: "Streaming **Bold") }
        let rest = [replacing(lines[delta], with: " text** done.")] + lines[(delta + 1)...].map { replacing($0, with: "Streaming **Bold text** done.") }
        let head = daemon.home.appending(path: "stream-head.jsonl")
        let tail = daemon.home.appending(path: "stream-tail.jsonl")
        try (first.joined(separator: "\n") + "\n").write(to: head, atomically: true, encoding: .utf8)
        try (rest.joined(separator: "\n") + "\n").write(to: tail, atomically: true, encoding: .utf8)
        let script = daemon.home.appending(path: "fake-claude-stream")
        try """
        #!/bin/zsh -f
        \(namingOneShot(gated: false))\(Self.awaitPrompt)
        cat \(head.path)
        while [[ ! -e \(streamReleaseMarker.path) ]]; do sleep 0.1; done
        cat \(tail.path)
        while IFS= read -r input; do :; done

        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script)
    }

    /// The arguments of each launch of the resume fake `claude`, oldest first.
    func resumeFakeClaudeLaunches() -> [String] {
        ((try? String(contentsOf: daemon.home.appending(path: "launches.log"), encoding: .utf8)) ?? "")
            .split(separator: "\u{1E}").map(String.init)
    }

    /// A fake `claude` for the task card (#363), one turn per prompt: 1 writes two open tasks (`FIRST-REPLY`), 2 only
    /// answers (`SECOND-REPLY`), 3 marks both done (`THIRD-REPLY`), 4 only answers (`FOURTH-REPLY`).
    func installTodoFakeClaude() throws {
        // swiftlint:disable line_length
        func todos(_ status: String) -> String {
            #"{"todos":[{"content":"First step","status":"\#(status == "done" ? "completed" : "in_progress")","activeForm":"Doing the first step"},{"content":"Second step","status":"\#(status == "done" ? "completed" : "pending")","activeForm":"Doing the second step"}]}"#
        }
        func write(_ id: String, _ status: String) -> String {
            #"""
            {"type":"assistant","message":{"id":"msg_\#(id)","role":"assistant","content":[{"type":"tool_use","id":"toolu_\#(id)","name":"TodoWrite","input":\#(todos(status))}]},"parent_tool_use_id":null}
            {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_\#(id)","content":"ok","is_error":false}]},"parent_tool_use_id":null}
            """#
        }
        func reply(_ text: String) -> String {
            #"""
            {"type":"assistant","message":{"id":"msg_\#(text)","role":"assistant","content":[{"type":"text","text":"\#(text)"}]},"parent_tool_use_id":null}
            {"type":"result","subtype":"success","is_error":false,"result":"Done.","duration_ms":1,"total_cost_usd":0}
            """#
        }
        let initLine = #"{"type":"system","subtype":"init","cwd":"/work/project","session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"auto"}"#
        // swiftlint:enable line_length
        let turns = [
            [initLine, write("open", "open"), reply("FIRST-REPLY")], [reply("SECOND-REPLY")],
            [write("done", "done"), reply("THIRD-REPLY")], [reply("FOURTH-REPLY")],
        ]
        var paths: [String] = []
        for (index, lines) in turns.enumerated() {
            let turn = daemon.home.appending(path: "todo-turn-\(index).jsonl")
            try (lines.joined(separator: "\n") + "\n").write(to: turn, atomically: true, encoding: .utf8)
            paths.append(turn.path)
        }
        let script = daemon.home.appending(path: "fake-claude-todo")
        // Each turn waits for a prompt line (control requests aren't prompts).
        let turnsScript = paths.map { "\(Self.awaitPrompt)\ncat \($0)\n" }.joined()
        try "#!/bin/zsh -f\n\(turnsScript)while IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try #"{"claude":{"binaryPath":"\#(script.path)"}\#(TestDaemon.hostToolsOff)}"#.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// A fake `claude` whose first turn runs one Bash call (collapsed by default, id `toolu_bash`, so its row is
    /// `tool-line-toolu_bash`), then a long answer and `THE-END-MARKER`: the tool row sits above a transcript that
    /// overflows its pane, so it can be scrolled out of view and back.
    func installToolFakeClaude() throws {
        let filler = (1...40).map { "Paragraph \($0) of the answer." }.joined(separator: "\\n\\n")
        let turn = daemon.home.appending(path: "tool-turn.jsonl")
        try #"""
        {"type":"system","subtype":"init","cwd":"/work/project","session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"auto"}
        {"type":"assistant","message":{"id":"msg_tool","role":"assistant","content":[{"type":"tool_use","id":"toolu_bash","name":"Bash","input":{"command":"echo tool-output-line"}}]},"parent_tool_use_id":null}
        {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_bash","content":"tool-output-line\nsecond line\nthird line","is_error":false}]},"parent_tool_use_id":null}
        {"type":"assistant","message":{"id":"msg_long","role":"assistant","content":[{"type":"text","text":"\#(filler)"}]},"parent_tool_use_id":null}
        {"type":"assistant","message":{"id":"msg_end","role":"assistant","content":[{"type":"text","text":"THE-END-MARKER"}]},"parent_tool_use_id":null}
        {"type":"result","subtype":"success","is_error":false,"result":"Done.","duration_ms":1,"total_cost_usd":0}

        """#.write(to: turn, atomically: true, encoding: .utf8)
        let script = daemon.home.appending(path: "fake-claude-tool")
        try "#!/bin/zsh -f\n\(Self.awaitPrompt)\ncat \(turn.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script)
    }

    /// A fake `claude` whose first turn writes a 20-line file (a `Write`, id `toolu_edit`, row `tool-line-toolu_edit`,
    /// closed by default like every edit) and ends in `THE-END-MARKER`.
    func installEditFakeClaude(filePath: String = "/work/project/values.swift") throws {
        let content = (1...20).map { "let value\($0) = \($0)" }.joined(separator: "\\n")
        let turn = daemon.home.appending(path: "edit-turn.jsonl")
        try #"""
        {"type":"system","subtype":"init","cwd":"/work/project","session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"auto"}
        {"type":"assistant","message":{"id":"msg_edit","role":"assistant","content":[{"type":"tool_use","id":"toolu_edit","name":"Write","input":{"file_path":"\#(filePath)","content":"\#(content)"}}]},"parent_tool_use_id":null}
        {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_edit","content":"ok","is_error":false}]},"parent_tool_use_id":null}
        {"type":"assistant","message":{"id":"msg_end","role":"assistant","content":[{"type":"text","text":"THE-END-MARKER"}]},"parent_tool_use_id":null}
        {"type":"result","subtype":"success","is_error":false,"result":"Done.","duration_ms":1,"total_cost_usd":0}

        """#.write(to: turn, atomically: true, encoding: .utf8)
        let script = daemon.home.appending(path: "fake-claude-edit")
        try "#!/bin/zsh -f\n\(Self.awaitPrompt)\ncat \(turn.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script)
    }

    /// A fake `claude` whose first turn runs three `Bash` calls in a row (ids `toolu_g1`...`toolu_g3`, descriptions "List
    /// one"...: one tool group, row `tool-group-toolu_g1`) and ends in `THE-END-MARKER`.
    /// `overflowing` (#1704): 32,000 characters of output each ("one-output xxx…"), then five more calls whose inputs nearly
    /// fill the daemon's 1 MiB window, so a client connecting later gets the first call's output only when it asks.
    func installToolRunFakeClaude(overflowing: Bool = false) throws {
        let turn = daemon.home.appending(path: "tool-run-turn.jsonl")
        var lines = [#"{"type":"system","subtype":"init","cwd":"/work/project","session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"auto"}"#]
        // Under the daemon's caps for a tool input: 32,768 characters a string, 256 KiB in all.
        let filler = Array(repeating: "\"\(String(repeating: "x", count: 28_000))\"", count: 7).joined(separator: ",")
        for (index, word) in (["one", "two", "three"] + (overflowing ? ["four", "five", "six", "seven", "eight"] : [])).enumerated() {
            let number = index + 1
            let padding = number > 3 ? #","padding":[\#(filler)]"# : ""
            let output = overflowing && number <= 3 ? "\(word)-output " + String(repeating: "x", count: 32_000) : word
            lines.append(#"{"type":"assistant","message":{"id":"msg_g\#(number)","role":"assistant","content":[{"type":"tool_use","id":"toolu_g\#(number)","name":"Bash","input":{"command":"echo \#(word)","description":"List \#(word)"\#(padding)}}]},"parent_tool_use_id":null}"#)
            lines.append(#"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_g\#(number)","content":"\#(output)","is_error":false}]},"parent_tool_use_id":null}"#)
        }
        lines.append(#"{"type":"assistant","message":{"id":"msg_end","role":"assistant","content":[{"type":"text","text":"THE-END-MARKER"}]},"parent_tool_use_id":null}"#)
        lines.append(#"{"type":"result","subtype":"success","is_error":false,"result":"Done.","duration_ms":1,"total_cost_usd":0}"#)
        try (lines.joined(separator: "\n") + "\n").write(to: turn, atomically: true, encoding: .utf8)
        let script = daemon.home.appending(path: "fake-claude-tool-run")
        try "#!/bin/zsh -f\n\(Self.awaitPrompt)\ncat \(turn.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script)
    }

    /// The browser finishes the sign-in: the fake `claude auth login` exits 0.
    func finishBrowserLogin() throws {
        try Data().write(to: daemon.home.appending(path: "login-callback"))
    }

    /// A fake `claude` whose first launch (`--session-id`) answers its first prompt with the whole `LargeTranscript` as
    /// one live turn (the daemon stores it in its conversation store, which a restarted daemon reloads from: #869) and
    /// also writes it as the session's Claude transcript (the template in the daemon's home, `@ID@` replaced by the
    /// session id, at `<config dir>/projects/<working directory, non-alphanumerics as ->/<id>.jsonl` like the real CLI),
    /// which a restarted daemon needs to `--resume` it. A `--resume` launch answers with `LargeTranscript.writtenReply`.
    /// The config dir is `claudeConfigDirectory` (through `env.CLAUDE_CONFIG_DIR`, which the daemon reads too), and the
    /// script refuses any other place, so the real `~/.claude` is never written. Returns the template.
    @discardableResult
    func installLargeTranscriptFakeClaude() throws -> URL {
        let lines = try LargeTranscript.lines()
        let template = daemon.home.appending(path: "large-transcript.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: template, atomically: true, encoding: .utf8)
        let initLine = #"{"type":"system","subtype":"init","cwd":"/work/project","session_id":"@ID@","tools":[],"mcp_servers":[],"model":"claude-sonnet-5-5","permissionMode":"auto"}"#
        func resultLine(_ text: String) -> String {
            #"{"type":"result","subtype":"success","is_error":false,"result":"\#(text)","duration_ms":1,"total_cost_usd":0}"#
        }
        // Transcript lines read as stream lines too: the same `type`/`uuid`/`message`, the stream's extra fields optional.
        let large = daemon.home.appending(path: "large-transcript-stream.jsonl")
        try ([initLine] + lines + [resultLine(LargeTranscript.lastMarker)]).joined(separator: "\n").appending("\n")
            .write(to: large, atomically: true, encoding: .utf8)
        let turn = daemon.home.appending(path: "large-transcript-turn.jsonl")
        try """
        \(initLine)
        {"type":"assistant","message":{"id":"msg_written","role":"assistant","content":[{"type":"text","text":"\(LargeTranscript.writtenReply)"}]},"parent_tool_use_id":null}
        \(resultLine(LargeTranscript.writtenReply))

        """.write(to: turn, atomically: true, encoding: .utf8)
        let home = daemon.home.path
        let script = daemon.home.appending(path: "fake-claude-large")
        try """
        #!/bin/zsh -f
        \(Self.awaitPrompt)
        args=("$@")
        resume=0
        for i in {1..$#args}; do
          if [[ $args[i] == --session-id || $args[i] == --resume ]]; then id=$args[i+1]; fi
          if [[ $args[i] == --resume ]]; then resume=1; fi
        done
        if (( resume )); then
          sed "s/@ID@/$id/g" \(turn.path)
          while IFS= read -r input; do :; done
          exit 0
        fi
        dir=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
        # Only ever inside the test's throwaway home: the real ~/.claude stays untouched.
        case $dir in
          (\(home)/*|/private\(home)/*) ;;
          (*) print -r -- "fake claude: refusing to write a transcript under $dir" >&2; exit 1 ;;
        esac
        cwd=${PWD:A}
        folder=$dir/projects/${cwd//[^A-Za-z0-9]/-}
        mkdir -p $folder
        sed "s/@ID@/$id/g" \(template.path) > $folder/$id.jsonl
        sed "s/@ID@/$id/g" \(large.path)
        while IFS= read -r input; do :; done

        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script, isolatingClaudeConfig: true)
        return template
    }
}

/// A large Claude conversation in Claude's transcript format, generated in code (not a recorded fixture), for
/// `TranscriptScrollPerfUITests` (#106): `exchangeCount` prompt/answer exchanges mixing headings, paragraphs, bullet
/// lists, fenced code (swift/json/bash), Read/Bash/Grep/Edit tool calls with their results, and, at `contextExchanges`,
/// `/context`-style answers of five 40-row markdown tables each (inline code, bold, a right-aligned number column).
/// The first prompt contains `firstMarker`, the last answer is `lastMarker`. Lines carry `@ID@` for the session id.
///
/// Sizing: the daemon cuts a subscribe snapshot to `ConversationWindow.snapshotByteBudget` (1 MiB of encoded items plus
/// their tool results; there is no item cap), and the app fetches older items (`agent.history`, a page is at most 200
/// items and 4 MiB) only when the snapshot says `hasMore`, through the transcript's `load-earlier` button. Nothing on the
/// client caps rows, so bytes alone trigger paging. Megabytes of rendered markdown would be far too tall to scroll
/// through in a UI test, so most of the bytes sit in the tool calls' inputs, which a collapsed tool line never shows (the
/// window leaves larger results out, so they no longer fill it, #1704): each exchange carries three calls with
/// `inputPadding` unused characters and a result of `resultLength` (under `ToolResult.maxContentLength`, 32,768, so
/// none is cut). The transcript is ~6.0 MB, 241 items (after the prompt that streams it). A restarted daemon serves them
/// from its conversation store (#869): the snapshot is the newest 1 MiB, the pages older ones; the oldest exchanges,
/// with the first marker, arrive after a couple of `load-earlier` clicks.
/// Kept in step by hand with `TranscriptLargeConversation` (its newest rows, for PercolatorUI's tests) and
/// `TranscriptScrollBenchmark.contextMessage` in `packages/PercolatorUI/Tests/PercolatorUITests`: a change to the shape of
/// one goes to the others.
enum LargeTranscript {
    static let firstMarker = "TRANSCRIPT-FIRST-MARKER"
    static let lastMarker = "TRANSCRIPT-LAST-MARKER"
    /// What the fake `claude` answers to the prompt that writes the transcript.
    static let writtenReply = "Large transcript written."
    static let exchangeCount = 60
    /// Exchanges (0-based) whose closing answer is a `/context`-style table report: one in the paged-in part, four near
    /// the bottom, where `TranscriptScrollPerfUITests` measures.
    static let contextExchanges: Set<Int> = [4, 46, 50, 54, 58]
    static let resultLength = 8_000
    static let inputPadding = 24_000

    private static let topics = [
        "the module layout", "the frame codec", "the session store", "error handling", "the diff watcher",
        "terminal scrollback", "remote pairing", "agent settings", "the task book", "transcript paging",
    ]

    /// The transcript's lines, oldest first.
    static func lines() throws -> [String] {
        var lines: [String] = []
        let padding = String(repeating: "x", count: inputPadding)
        for exchange in 0 ..< exchangeCount {
            let number = exchange + 1
            let topic = topics[exchange % topics.count]
            let prompt = exchange == 0 ? "\(firstMarker) Walk me through \(topic)." : "Exchange \(number): now look at \(topic)."
            lines.append(try user(id: "u-\(number)", content: prompt))
            let file = "/work/project/Sources/Module\(number).swift"
            lines.append(try assistant(id: "msg_\(number)_a", content: [
                ["type": "text", "text": markdown(exchange: exchange, topic: topic)],
                ["type": "tool_use", "id": "toolu_\(number)_read", "name": "Read", "input": ["file_path": file, "padding": padding]],
                ["type": "tool_use", "id": "toolu_\(number)_bash", "name": "Bash", "input": ["command": "swift build --package-path packages/Module\(number)", "padding": padding]],
                ["type": "tool_use", "id": "toolu_\(number)_grep", "name": "Grep", "input": ["pattern": "func handle\(number)", "padding": padding]],
            ]))
            lines.append(try user(id: "u-\(number)-results", content: [
                result("toolu_\(number)_read", filler(number) { "\($0)\tlet value\($0) = try await store.load(id: \(number), index: \($0)) // keeps the cache warm" }),
                result("toolu_\(number)_bash", filler(number) { "[\($0)/400] Compiling Module\(number) File\($0).swift (debug, arm64) in 0.0\($0 % 10)s" }),
                result("toolu_\(number)_grep", filler(number) { "Sources/Module\(number)/File\($0).swift:\($0 * 3):    func handle\(number)(_ event: Event\($0)) async throws {" }),
            ]))
            lines.append(try assistant(id: "msg_\(number)_b", content: [
                ["type": "tool_use", "id": "toolu_\(number)_edit", "name": "Edit", "input": [
                    "file_path": file, "old_string": "let retries = 3", "new_string": "let retries = 5\nlet backoff = Duration.seconds(\(number))",
                ]],
            ]))
            lines.append(try user(id: "u-\(number)-edit", content: [result("toolu_\(number)_edit", "The file \(file) has been updated.")]))
            let closing = contextExchanges.contains(exchange)
                ? contextMessage(exchange: number)
                : "That covers \(topic). The change keeps **\(number)** call sites unchanged and moves the retry policy next to `Module\(number)`."
            lines.append(try assistant(id: "msg_\(number)_c", content: [["type": "text", "text": closing]]))
        }
        lines.append(try assistant(id: "msg_last", content: [["type": "text", "text": lastMarker]]))
        return lines
    }

    /// Claude's `/context` report as markdown tables (like `TranscriptScrollBenchmark.contextMessage(tables: true)`).
    static func contextMessage(exchange: Int) -> String {
        var text = "## Context Usage (exchange \(exchange))\n\n**Model:** claude-sonnet-5-5  \n**Tokens:** 52.1k / 200k (26%)\n\n"
        for section in ["Estimated usage by category", "MCP Tools", "Custom Agents", "Memory Files", "Skills"] {
            text += "### \(section)\n\n| Name | Source | Tokens |\n|------|--------|-------:|\n"
            for index in 0 ..< 40 {
                text += "| `item-\(index)-\(section.prefix(3))` | **plugin** | \(index * 37 + exchange) |\n"
            }
            text += "\n"
        }
        return text
    }

    /// A heading, a paragraph, and (rotating, so the answers aren't all equally tall) a bullet list and a fenced code block.
    private static func markdown(exchange: Int, topic: String) -> String {
        var text = "## Step \(exchange + 1): \(topic)\n\n"
        text += "Here is how **\(topic)** fits together. The entry point is `Module\(exchange + 1)`, which owns its state and "
            + "hands work to a *single* actor, so nothing races. I'll read the file, build it and look for the handlers.\n\n"
        if exchange.isMultiple(of: 2) {
            text += "- The public surface is `start()` and `stop()`.\n- Errors are typed: `ModuleError.timedOut`.\n"
                + "- **Retries** back off exponentially.\n- Tests use a fake clock.\n\n"
        }
        switch exchange % 3 {
        case 0:
            text += "```swift\nactor Module\(exchange + 1) {\n    private var retries = 3\n\n    func start() async throws {\n"
                + "        for attempt in 0 ..< retries {\n            try await connect(attempt: attempt)\n        }\n    }\n}\n```\n"
        case 1:
            text += "```json\n{\n  \"module\": \"Module\(exchange + 1)\",\n  \"retries\": 3,\n  \"backoff\": [1, 2, 4],\n  \"enabled\": true\n}\n```\n"
        default:
            text += "```bash\nswift build --package-path packages/Module\(exchange + 1)\nswift test --filter Module\(exchange + 1)Tests\n```\n"
        }
        return text
    }

    /// `resultLength` characters at most: a header, then `line(1)`, `line(2)`, … while they fit (all ASCII).
    private static func filler(_ exchange: Int, line: (Int) -> String) -> String {
        var text = "Output for exchange \(exchange)\n"
        var index = 1
        while true {
            let next = line(index) + "\n"
            if text.utf8.count + next.utf8.count > resultLength { return text }
            text += next
            index += 1
        }
    }

    private static func result(_ toolUseID: String, _ content: String) -> [String: Any] {
        ["type": "tool_result", "tool_use_id": toolUseID, "content": content, "is_error": false]
    }

    private static func user(id: String, content: Any) throws -> String {
        try line(["type": "user", "uuid": id, "sessionId": "@ID@", "message": ["role": "user", "content": content]])
    }

    private static func assistant(id: String, content: [[String: Any]]) throws -> String {
        try line([
            "type": "assistant", "uuid": "line-\(id)", "sessionId": "@ID@",
            "message": ["id": id, "type": "message", "role": "assistant", "model": "claude-sonnet-5-5", "content": content],
        ])
    }

    private static func line(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]), as: UTF8.self)
    }
}

extension PercolatorUITestCase {
    /// The recorded tool-approval turn (`Bash` asking to `touch made-by-bash.txt`).
    static let toolApprovalFixture = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/tool-approval.jsonl")

    /// A fake `claude` whose turn stops on an approval: after the prompt it prints the recorded tool-approval turn up to
    /// and including its `can_use_tool` control request, then reads stdin. With `finishingOnAnswer`, the daemon's
    /// `control_response` makes it print the rest of the recorded turn (the tool result, the closing text, `result`), so
    /// the turn ends (the received line is written to `<home>/permission-answer.txt`); otherwise it idles and the session waits on that approval until the test ends.
    func installPermissionFakeClaude(finishingOnAnswer: Bool = false) throws {
        let lines = try String(contentsOf: Self.toolApprovalFixture, encoding: .utf8).split(separator: "\n").map(String.init)
        let request = try XCTUnwrap(
            lines.firstIndex { $0.contains(#""type":"control_request""#) && $0.contains(#""subtype":"can_use_tool""#) },
            "the tool-approval fixture has no can_use_tool request"
        )
        let turn = lines[...request].joined(separator: "\n") + "\n"
        guard finishingOnAnswer else { return try installFakeClaude(turn: turn) }
        let first = daemon.home.appending(path: "turn.jsonl")
        let rest = daemon.home.appending(path: "turn-after-answer.jsonl")
        try turn.write(to: first, atomically: true, encoding: .utf8)
        try (lines[(request + 1)...].joined(separator: "\n") + "\n").write(to: rest, atomically: true, encoding: .utf8)
        let script = daemon.home.appending(path: "fake-claude")
        let answerFile = daemon.home.appending(path: "permission-answer.txt").path
        let waitForAnswer = #"while IFS= read -r input || exit 0; do if [[ $input == *'"type":"control_response"'* ]]; then print -r -- "$input" > '"# + answerFile + #"'; break; fi; done"#
        try "#!/bin/zsh -f\n\(Self.awaitPrompt)\ncat \(first.path)\n\(waitForAnswer)\ncat \(rest.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let config = #"{"claude":{"binaryPath":"\#(script.path)"}\#(TestDaemon.hostToolsOff)}"#
        try config.write(to: daemon.home.appending(path: "config.json"), atomically: true, encoding: .utf8)
    }

    /// A fake `claude` whose turn never ends: after the prompt it prints only the recorded text turn's `init` line, then
    /// idles, so the session stays running (glyph working) until the test ends.
    func installWorkingFakeClaude() throws {
        let lines = try String(contentsOf: Self.textTurnFixture, encoding: .utf8).split(separator: "\n").map(String.init)
        let initLine = try XCTUnwrap(lines.first { $0.contains(#""subtype":"init""#) }, "the text-turn fixture has no init line")
        try installFakeClaude(turn: initLine + "\n")
    }
}
