import Foundation
@testable import PercolatorCore

/// A stand-in `claude` executable. Each launch replays the next queued scenario and logs its arguments
/// (and its account variables, `launchEnvironments()`) and everything written to its stdin, so tests can drive a whole agent turn without spending tokens.
///
/// Scenario steps are printed verbatim (one NDJSON line each), except for directives:
/// `#await` reads one stdin line; `#hang` reads stdin until it closes, then exits 0;
/// `#sleep S`; `#holder S` leaves a `sleep S` in its own session (it escapes the process group) holding stdout open, its pid in `holder.pid`; `#stderr TEXT`; `#exit N`. `@SESSION@` in a printed line becomes the session ID the fake was
/// launched with (`--session-id` or `--resume`). After the last step the fake idles, logging stdin, until stdin closes.
///
/// On a terminal (stdin is a tty) it is the TUI of a hand-off: it prints each argument as `TUI:<arg>`, then `READY`, and answers
/// `echo X`, `env NAME` and `exit N` read from the terminal (no scenario is used).
struct FakeClaude {
    let directory: URL

    var executable: URL { directory.appending(path: "claude") }
    /// Must be in the launched process's environment.
    var environment: [String: String] { ["FAKE_CLAUDE_DIR": directory.path] }

    static let script = #"""
    #!/bin/zsh -f
    dir=$FAKE_CLAUDE_DIR
    { print -r -- '--- launch'; for arg in "$@"; do print -r -- "$arg"; done } >> "$dir/argv.log"
    { print -r -- '--- launch'; for name in CLAUDE_CONFIG_DIR CLAUDE_SECURESTORAGE_CONFIG_DIR; do [[ -n ${(P)name-} ]] && print -r -- "$name=${(P)name}"; done } >> "$dir/env.log"
    if [[ -t 0 ]]; then
      stty -echo
      for arg in "$@"; do print -r -- "TUI:$arg"; done
      print -r -- READY
      while IFS= read -r line; do
        case $line in
          'echo '*) print -r -- "${line#echo }" ;;
          'env '*) print -r -- "${(P)${line#env }}" ;;
          'exit '*) exit ${line#exit } ;;
        esac
      done
      exit 0
    fi
    session=""
    for (( i = 1; i < $#; i++ )); do
      case ${@[i]} in --session-id|--resume) session=${@[i+1]} ;; esac
    done
    scenarios=("$dir"/*.scenario(N))
    (( $#scenarios )) || { print -u2 "fake claude: no scenario queued"; exit 97 }
    scenario=$scenarios[1]
    mv "$scenario" "$scenario.used"
    exec 3< "$scenario.used"
    while IFS= read -r -u 3 step; do
      case $step in
        '#await') IFS= read -r input || exit 0; print -r -- "$input" >> "$dir/stdin.log" ;;
        '#hang') while IFS= read -r input; do print -r -- "$input" >> "$dir/stdin.log"; done; exit 0 ;;
        '#holder '*) perl -MPOSIX -e 'POSIX::setsid(); open(my $f, ">", "$ARGV[0]/holder.pid"); print $f $$; close $f; exec "sleep", $ARGV[1]' "$dir" ${step#'#holder '} </dev/null 2>/dev/null & ;;
        '#sleep '*) sleep ${step#'#sleep '} ;;
        '#stderr '*) print -r -u2 -- "${step#'#stderr '}" ;;
        '#exit '*) exit ${step#'#exit '} ;;
        *) print -r -- "${step//@SESSION@/$session}" ;;
      esac
    done
    while IFS= read -r input; do print -r -- "$input" >> "$dir/stdin.log"; done
    """#

    static func make(in parent: URL) throws -> FakeClaude {
        let directory = parent.appending(path: "fake-claude-\(UUID().uuidString.prefix(6).lowercased())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fake = FakeClaude(directory: directory)
        try script.write(to: fake.executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.executable.path)
        return fake
    }

    /// Queues the scenario for the next launch (launches consume scenarios in the order queued).
    func enqueue(_ steps: [String]) throws {
        let queued = (try FileManager.default.contentsOfDirectory(atPath: directory.path)).filter { $0.contains(".scenario") }.count
        let name = String(format: "%03d.scenario", queued + 1)
        try (steps.joined(separator: "\n") + "\n").write(to: directory.appending(path: name), atomically: true, encoding: .utf8)
    }

    /// The arguments of each launch so far.
    func launches() -> [[String]] {
        guard let log = try? String(contentsOf: directory.appending(path: "argv.log"), encoding: .utf8) else { return [] }
        return log.components(separatedBy: "--- launch\n").dropFirst().map { $0.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).dropLast() }.map(Array.init)
    }

    /// The account-related variables (`CLAUDE_CONFIG_DIR`, `CLAUDE_SECURESTORAGE_CONFIG_DIR`) each launch had, when set.
    func launchEnvironments() -> [[String: String]] {
        guard let log = try? String(contentsOf: directory.appending(path: "env.log"), encoding: .utf8) else { return [] }
        return log.components(separatedBy: "--- launch\n").dropFirst().map { block in
            var environment: [String: String] = [:]
            for line in block.split(separator: "\n") {
                guard let equals = line.firstIndex(of: "=") else { continue }
                environment[String(line[..<equals])] = String(line[line.index(after: equals)...])
            }
            return environment
        }
    }

    /// Every line written to the fake's stdin so far, across launches.
    func stdinLines() -> [String] {
        guard let log = try? String(contentsOf: directory.appending(path: "stdin.log"), encoding: .utf8) else { return [] }
        return log.split(separator: "\n").map(String.init)
    }

    /// Polls until at least `count` stdin lines were logged.
    func waitForStdin(count: Int) async throws -> [String] {
        for _ in 0 ..< 250 {
            let lines = stdinLines()
            if lines.count >= count { return lines }
            try await Task.sleep(for: .milliseconds(20))
        }
        return stdinLines()
    }

    /// The pid of the stdout holder left by `#holder`, once it has started.
    func waitForHolder() async throws -> pid_t {
        for _ in 0 ..< 250 {
            if let text = try? String(contentsOf: directory.appending(path: "holder.pid"), encoding: .utf8), let pid = pid_t(text) { return pid }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.fileNoSuchFile)
    }

    func configuration(arguments: [String] = [], workspace: URL) -> ProcessConfiguration {
        ProcessConfiguration(executable: executable, arguments: arguments, environment: environment, currentDirectory: workspace)
    }
}

/// Minimal Claude stream-json lines for fake scenarios.
enum FakeLine {
    static func initialize(sessionID: String = "@SESSION@") -> String {
        #"{"type":"system","subtype":"init","session_id":"\#(sessionID)","model":"claude-test","cwd":"/work","permissionMode":"default","slash_commands":["compact"],"claude_code_version":"9.9.9"}"#
    }

    static func text(_ text: String, messageID: String = "msg_1") -> String {
        #"{"type":"assistant","message":{"id":"\#(messageID)","role":"assistant","content":[{"type":"text","text":"\#(text)"}]},"parent_tool_use_id":null}"#
    }

    static func toolUse(id: String, command: String, messageID: String = "msg_1") -> String {
        #"{"type":"assistant","message":{"id":"\#(messageID)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"Bash","input":{"command":"\#(command)"}}]},"parent_tool_use_id":null}"#
    }

    static func permission(requestID: String, toolUseID: String, command: String) -> String {
        #"{"type":"control_request","request_id":"\#(requestID)","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"\#(command)"},"tool_use_id":"\#(toolUseID)"}}"#
    }

    static func toolResult(toolUseID: String, content: String) -> String {
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(toolUseID)","content":"\#(content)","is_error":false}]},"parent_tool_use_id":null}"#
    }

    static func result(_ text: String) -> String {
        #"{"type":"result","subtype":"success","is_error":false,"result":"\#(text)","duration_ms":5,"total_cost_usd":0}"#
    }

    /// A turn that failed with `text`, as `claude -p` reports an API error (an expired login, say).
    static func errorResult(_ text: String) -> String {
        #"{"type":"result","subtype":"success","is_error":true,"result":"\#(text)","duration_ms":5,"total_cost_usd":0}"#
    }

    static let interrupted = #"{"type":"result","subtype":"error_during_execution","is_error":true,"duration_ms":5,"total_cost_usd":0}"#

    /// One complete text turn answering one prompt.
    static func textTurn(sessionID: String = "@SESSION@", reply: String) -> [String] {
        ["#await", initialize(sessionID: sessionID), text(reply), result(reply)]
    }
}
