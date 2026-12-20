import Foundation
import PercolatorProtocol
@testable import PercolatorCore

/// A stand-in `claude` executable. Each launch replays the next queued scenario and logs its arguments
/// (and its account variables, `launchEnvironments()`) and everything written to its stdin, so tests can drive a whole agent turn without spending tokens.
///
/// Scenario steps are printed verbatim (one NDJSON line each), except for directives:
/// `#await` reads one stdin line, past (but logging) any `initialize`/`get_settings` request it meets, so a scenario that doesn't answer the runner's startup requests still awaits the prompt; `#control JSON` reads one stdin line (a control request), logs it and answers it with a success `control_response` of the same `request_id` whose payload is JSON; `#control-error MESSAGE` answers with an error one (MESSAGE needs no JSON escaping); `#control-silent` reads one line and answers nothing; `#hang` reads stdin until it closes, then exits 0;
/// `#sleep S`; `#holder S` leaves a `sleep S` in its own session (it escapes the process group) holding stdout open, its pid in `holder.pid`; `#stderr TEXT`; `#exit N`. `#partial TEXT` prints TEXT without a newline (a prompt); `#waitfile NAME` waits until `NAME` exists in the fake's directory (`touch`, the browser finishing a sign-in), or exits 1 once orphaned (a killed test run); `#signal N` kills the fake with signal N; `#ignoreterm` ignores SIGTERM from then on (inherited by its children, so only SIGKILL ends it); `#touch NAME` creates `NAME` in the fake's directory: the steps before it (a trap, a printed line) are done, a test awaits `reached(NAME)` before it signals the fake or depends on them (#775); `#closestdin` closes its stdin (writes to it then fail); `#browser URL` runs `$BROWSER URL` (the CLI opening the sign-in page; nothing when BROWSER is unset). Each launch's working directory is logged (`launchDirectories()`), its `PATH` (`launchPaths()`), its `ZDOTDIR`/`PERCOLATOR_SHIMS_DIR` (`launchZshVariables()`), and so is its pid (`launchPIDs()`); a `--mcp-config` file is copied as `mcp-<n>.json` (`mcpConfigs()`), `PERCOLATOR_MCP_*` go to `env.log`. `@SESSION@` in a printed line becomes the session ID the fake was
/// launched with (`--session-id` or `--resume`), `@PROMPT@` the `uuid` of the last prompt an `#await` read (in a `#control` payload too), `@REQUEST@` the `request_id` of the last control request one read. After the last step the fake idles, logging stdin, until stdin closes,
/// refusing any `get_settings` control request it reads then.
struct FakeClaude {
    let directory: URL

    var executable: URL { directory.appending(path: "claude") }
    /// Must be in the launched process's environment.
    var environment: [String: String] { ["FAKE_CLAUDE_DIR": directory.path] }

    static let script = #"""
    #!/bin/zsh -f
    dir=$FAKE_CLAUDE_DIR
    { print -r -- '--- launch'; for arg in "$@"; do print -r -- "$arg"; done } >> "$dir/argv.log"
    { print -r -- '--- launch'; for name in CLAUDE_CONFIG_DIR CLAUDE_SECURESTORAGE_CONFIG_DIR PERCOLATOR_MCP_SOCKET PERCOLATOR_MCP_TOKEN PERCOLATOR_MCP_SESSION; do [[ -n ${(P)name-} ]] && print -r -- "$name=${(P)name}"; done } >> "$dir/env.log"
    for (( i = 1; i < $#; i++ )); do
      if [[ ${@[i]} == --mcp-config ]]; then copies=("$dir"/mcp-*.json(N)); cp -- "${@[i+1]}" "$dir/mcp-$(( $#copies + 1 )).json"; fi
    done
    print -r -- "$PWD" >> "$dir/cwd.log"
    print -r -- $$ >> "$dir/pid.log"
    print -r -- "${BROWSER-}" >> "$dir/browser.log"
    print -r -- "${PATH-}" >> "$dir/path.log"
    print -r -- "${ZDOTDIR-}|${PERCOLATOR_SHIMS_DIR-}" >> "$dir/zsh.log"
    print -r -- "${XCSLOT_CHECKOUT-unset}|${XCSLOT_CHECKOUT_LABEL-unset}|${XCSLOT_SIM_ISOLATION-unset}" >> "$dir/checkout.log"
    print -r -- "${XCSLOT_HOME-unset}|${XCSLOT_SIM_PREFIX-unset}" >> "$dir/xcslot.log"
    print -r -- "${DEVELOPER_DIR-unset}" >> "$dir/xcode.log"
    print -r -- "${XCSLOT_UI_SCREEN-unset}" >> "$dir/uiscreen.log"
    session="" prompt="" request=""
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
        '#await')
          while IFS= read -r input || exit 0; do
            print -r -- "$input" >> "$dir/stdin.log"
            [[ $input == *'"subtype":"initialize"'* || $input == *'"subtype":"get_settings"'* ]] || break
          done
          key='"uuid":"'
          if [[ $input == *$key* ]]; then prompt=${input#*$key}; prompt=${prompt%%\"*}; fi
          key='"request_id":"'
          if [[ $input == *$key* ]]; then request=${input#*$key}; request=${request%%\"*}; fi ;;
        '#control '*)
          IFS= read -r input || exit 0; print -r -- "$input" >> "$dir/stdin.log"
          key='"request_id":"'; rid=${input#*$key}; rid=${rid%%\"*}
          print -r -- "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$rid\",\"response\":${${step#'#control '}//@PROMPT@/$prompt}}}" ;;
        '#control-error '*)
          IFS= read -r input || exit 0; print -r -- "$input" >> "$dir/stdin.log"
          key='"request_id":"'; rid=${input#*$key}; rid=${rid%%\"*}
          print -r -- "{\"type\":\"control_response\",\"response\":{\"subtype\":\"error\",\"request_id\":\"$rid\",\"error\":\"${step#'#control-error '}\"}}" ;;
        '#control-silent') IFS= read -r input || exit 0; print -r -- "$input" >> "$dir/stdin.log" ;;
        '#hang') while IFS= read -r input; do print -r -- "$input" >> "$dir/stdin.log"; done; exit 0 ;;
        '#holder '*) perl -MPOSIX -e 'POSIX::setsid(); open(my $f, ">", "$ARGV[0]/holder.pid"); print $f $$; close $f; exec "sleep", $ARGV[1]' "$dir" ${step#'#holder '} </dev/null 2>/dev/null & ;;
        '#sleep '*) sleep ${step#'#sleep '} ;;
        '#partial '*) print -rn -- "${step#'#partial '}" ;;
        # A killed test run never touches the file: once reparented (ppid 1) the fake ends instead of looping forever.
        '#waitfile '*) zmodload zsh/system; while [[ ! -e $dir/${step#'#waitfile '} ]]; do (( sysparams[ppid] != 1 )) || exit 1; sleep 0.05; done ;;
        '#signal '*) kill -${step#'#signal '} $$ ;;
        '#closestdin') exec 0<&- ;;
        '#trapterm') trap 'print -r -- term >> "$dir/term.log"; exit 0' TERM ;;
        '#ignoreterm') trap '' TERM ;;
        '#touch '*) : > "$dir/${step#'#touch '}" ;;
        '#stderr '*) print -r -u2 -- "${step#'#stderr '}" ;;
        '#browser '*) [[ -n ${BROWSER-} ]] && "$BROWSER" "${step#'#browser '}" ;;
        '#exit '*) exit ${step#'#exit '} ;;
        *) step=${step//@SESSION@/$session}; step=${step//@REQUEST@/$request}; print -r -- "${step//@PROMPT@/$prompt}" ;;
      esac
    done
    # A get_settings past the scenario (the catalog probe's, #668) is refused, so a probe scenario that doesn't answer it
    # ends on its answers instead of the probe's timeout.
    while IFS= read -r input; do
      print -r -- "$input" >> "$dir/stdin.log"
      if [[ $input == *'"type":"control_request"'* && $input == *'"subtype":"get_settings"'* ]]; then
        key='"request_id":"'; rid=${input#*$key}; rid=${rid%%\"*}
        print -r -- "{\"type\":\"control_response\",\"response\":{\"subtype\":\"error\",\"request_id\":\"$rid\",\"error\":\"unanswered\"}}"
      fi
    done
    """#

    static func make(in parent: URL) throws -> FakeClaude {
        let directory = parent.appending(path: "fake-claude-\(UUID().uuidString.prefix(6).lowercased())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fake = FakeClaude(directory: directory)
        try FakeExecutable.install(script, at: fake.executable)
        return fake
    }

    /// Queues the scenario for the next launch (launches consume scenarios in the order queued).
    func enqueue(_ steps: [String]) throws {
        let queued = (try FileManager.default.contentsOfDirectory(atPath: directory.path)).filter { $0.contains(".scenario") }.count
        let name = String(format: "%03d.scenario", queued + 1)
        try (steps.joined(separator: "\n") + "\n").write(to: directory.appending(path: name), atomically: true, encoding: .utf8)
    }

    /// The arguments of each launch that has finished logging (its pid is written after argv, so a launch whose argv is still
    /// being written is not returned: the script logs `--- launch` first, then one line per argument).
    func launches() -> [[String]] {
        // Pids first: a launch that completes between the two reads must not be cut to the argv read before it finished.
        let complete = launchPIDs().count
        guard let log = try? String(contentsOf: directory.appending(path: "argv.log"), encoding: .utf8) else { return [] }
        let parsed = log.components(separatedBy: "--- launch\n").dropFirst().map { $0.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).dropLast() }.map(Array.init)
        return Array(parsed.prefix(complete))
    }

    /// The account-related variables (`CLAUDE_CONFIG_DIR`, `CLAUDE_SECURESTORAGE_CONFIG_DIR`) each launch had, when set.
    func launchEnvironments() -> [[String: String]] {
        // Only launches whose pid is logged: the script writes the env block before the pid, so a launch still being logged is skipped.
        let complete = launchPIDs().count
        guard let log = try? String(contentsOf: directory.appending(path: "env.log"), encoding: .utf8) else { return [] }
        return log.components(separatedBy: "--- launch\n").dropFirst().map { block in
            var environment: [String: String] = [:]
            for line in block.split(separator: "\n") {
                guard let equals = line.firstIndex(of: "=") else { continue }
                environment[String(line[..<equals])] = String(line[line.index(after: equals)...])
            }
            return environment
        }.prefix(complete).map { $0 }
    }

    /// The `--mcp-config` file of each launch that had one, copied as the launch read it (the daemon removes the
    /// original when the launch ends), in launch order (stops at the first copy that isn't JSON).
    func mcpConfigs() -> [JSONValue] {
        var configs: [JSONValue] = []
        while let data = try? Data(contentsOf: directory.appending(path: "mcp-\(configs.count + 1).json")),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
            configs.append(value)
        }
        return configs
    }

    /// The working directory of each launch so far.
    func launchDirectories() -> [String] {
        guard let log = try? String(contentsOf: directory.appending(path: "cwd.log"), encoding: .utf8) else { return [] }
        return log.split(separator: "\n").map(String.init)
    }

    /// `XCSLOT_CHECKOUT|XCSLOT_CHECKOUT_LABEL|XCSLOT_SIM_ISOLATION` of each launch so far ("unset" for a missing one).
    func launchCheckouts() -> [String] {
        guard let log = try? String(contentsOf: directory.appending(path: "checkout.log"), encoding: .utf8) else { return [] }
        return log.split(separator: "\n").map(String.init)
    }

    /// `DEVELOPER_DIR` of each launch so far ("unset" when missing, #1066).
    func launchDeveloperDirs() -> [String] {
        guard let log = try? String(contentsOf: directory.appending(path: "xcode.log"), encoding: .utf8) else { return [] }
        return log.split(separator: "\n").map(String.init)
    }

    /// `XCSLOT_UI_SCREEN` of each launch so far ("unset" when missing, #1011).
    func launchUIScreens() -> [String] {
        guard let log = try? String(contentsOf: directory.appending(path: "uiscreen.log"), encoding: .utf8) else { return [] }
        return log.split(separator: "\n").map(String.init)
    }

    /// `XCSLOT_HOME|XCSLOT_SIM_PREFIX` of each launch so far ("unset" for a missing one).
    func launchStores() -> [String] {
        guard let log = try? String(contentsOf: directory.appending(path: "xcslot.log"), encoding: .utf8) else { return [] }
        return log.split(separator: "\n").map(String.init)
    }

    /// `BROWSER` of each launch so far ("" when unset).
    func launchBrowsers() -> [String] {
        guard let log = try? String(contentsOf: directory.appending(path: "browser.log"), encoding: .utf8) else { return [] }
        return log.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    /// `PATH` of each launch so far ("" when unset).
    func launchPaths() -> [String] {
        guard let log = try? String(contentsOf: directory.appending(path: "path.log"), encoding: .utf8) else { return [] }
        return log.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    /// `ZDOTDIR` and `PERCOLATOR_SHIMS_DIR` of each launch so far (keys present only when set and non-empty).
    func launchZshVariables() -> [[String: String]] {
        guard let log = try? String(contentsOf: directory.appending(path: "zsh.log"), encoding: .utf8) else { return [] }
        return log.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map { line in
            let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            var variables: [String: String] = [:]
            for (key, value) in zip(["ZDOTDIR", "PERCOLATOR_SHIMS_DIR"], fields) where !value.isEmpty { variables[key] = value }
            return variables
        }
    }

    /// The pid of each launch so far (empty: the fake never started).
    func launchPIDs() -> [pid_t] {
        guard let log = try? String(contentsOf: directory.appending(path: "pid.log"), encoding: .utf8) else { return [] }
        return log.split(separator: "\n").compactMap { pid_t($0) }
    }

    /// Whether a `#trapterm` step's SIGTERM handler ran (the process got its grace before any SIGKILL).
    var termHandled: Bool { FileManager.default.fileExists(atPath: directory.appending(path: "term.log").path) }

    /// Waits until a `#touch name` step ran (readiness, #775). False only when the test's time limit cancels the wait.
    func reached(_ name: String) async -> Bool {
        let path = directory.appending(path: name).path
        return await waitFor { FileManager.default.fileExists(atPath: path) }
    }

    /// Creates `name` in the fake's directory, releasing a `#waitfile name` step (the browser finishing a sign-in).
    func touch(_ name: String) throws {
        try Data().write(to: directory.appending(path: name))
    }

    /// Every line written to the fake's stdin so far, across launches, without a prompt's random `uuid`
    /// (`rawStdinLines()` keeps it), so a test can compare whole lines.
    func stdinLines() -> [String] {
        rawStdinLines().map { $0.replacing(/,"uuid":"[0-9a-f-]{36}"}$/, with: "}") }
    }

    func rawStdinLines() -> [String] {
        guard let log = try? String(contentsOf: directory.appending(path: "stdin.log"), encoding: .utf8) else { return [] }
        // Whole lines only: a long line the fake is still writing must not count (or match) as a line yet.
        var lines = log.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        lines.removeLast()
        return lines.filter { !$0.isEmpty }
    }

    /// The stdin lines that aren't control requests (prompts and answers), across launches.
    func userLines() -> [String] {
        stdinLines().filter { !$0.contains(#""type":"control_request""#) }
    }

    /// Polls until at least `count` stdin lines were logged. No deadline (`waitFor`): the test's time limit bounds it.
    func waitForStdin(count: Int) async throws -> [String] {
        _ = await waitFor { stdinLines().count >= count }
        return stdinLines()
    }

    /// Polls until a stdin line contains `text` (the daemon's own startup control requests come first), and returns it
    /// (nil once the test's time limit cancels the wait).
    func waitForStdinLine(containing text: String) async throws -> String? {
        _ = await waitFor { stdinLines().contains { $0.contains(text) } }
        return stdinLines().last { $0.contains(text) }
    }

    /// The pid of the stdout holder left by `#holder`, once it has started (throws once the test's time limit cancels
    /// the wait).
    func waitForHolder() async throws -> pid_t {
        var holder: pid_t?
        _ = await waitFor {
            holder = (try? String(contentsOf: directory.appending(path: "holder.pid"), encoding: .utf8)).flatMap { pid_t($0) }
            return holder != nil
        }
        guard let holder else { throw CocoaError(.fileNoSuchFile) }
        return holder
    }

    func configuration(arguments: [String] = [], workspace: URL) -> ProcessConfiguration {
        ProcessConfiguration(executable: executable, arguments: arguments, environment: environment, currentDirectory: workspace)
    }
}

/// Minimal Claude stream-json lines for fake scenarios.
enum FakeLine {
    /// `task_started` as Claude prints it; a background command by default (`type: "local_agent"` for a subagent).
    static func taskStarted(
        id: String, runID: String = "run-1", toolUseID: String, title: String, type: String = "local_bash",
        subagentType: String? = nil, prompt: String? = nil, background isBackgrounded: Bool? = nil
    ) -> String {
        let background = (isBackgrounded ?? (type == "local_bash")) ? "true" : "false"
        let subagent = subagentType.map { #","subagent_type":"\#($0)""# } ?? ""
        let promptField = prompt.map { #","prompt":"\#($0)""# } ?? ""
        return #"{"type":"system","subtype":"task_started","task_id":"\#(id)","run_id":"\#(runID)","tool_use_id":"\#(toolUseID)","description":"\#(title)","is_backgrounded":\#(background),"task_type":"\#(type)"\#(subagent)\#(promptField),"session_id":"@SESSION@"}"#
    }

    static func taskProgress(id: String, runID: String = "run-1", toolUseID: String, tokens: Int, toolUses: Int, lastTool: String) -> String {
        #"{"type":"system","subtype":"task_progress","task_id":"\#(id)","run_id":"\#(runID)","tool_use_id":"\#(toolUseID)","usage":{"total_tokens":\#(tokens),"tool_uses":\#(toolUses),"duration_ms":1000},"last_tool_name":"\#(lastTool)","session_id":"@SESSION@"}"#
    }

    /// `task_updated`; `endMs` is milliseconds since the epoch, `status` Claude's word (`completed`, `killed`, ...).
    static func taskUpdated(id: String, runID: String = "run-1", status: String, endMs: Int) -> String {
        #"{"type":"system","subtype":"task_updated","task_id":"\#(id)","run_id":"\#(runID)","patch":{"status":"\#(status)","end_time":\#(endMs)},"session_id":"@SESSION@"}"#
    }

    static func taskNotification(id: String, runID: String = "run-1", toolUseID: String, status: String, outputFile: String?) -> String {
        let file = outputFile.map { #","output_file":"\#($0)""# } ?? ""
        return #"{"type":"system","subtype":"task_notification","task_id":"\#(id)","run_id":"\#(runID)","tool_use_id":"\#(toolUseID)","status":"\#(status)"\#(file),"summary":"done","session_id":"@SESSION@"}"#
    }

    static func liveTasks(_ tasks: [(id: String, runID: String)]) -> String {
        let list = tasks.map { #"{"task_id":"\#($0.id)","run_id":"\#($0.runID)","task_type":"local_bash","description":"x"}"# }.joined(separator: ",")
        return #"{"type":"system","subtype":"background_tasks_changed","tasks":[\#(list)],"session_id":"@SESSION@"}"#
    }

    /// The Bash tool result of a command started in the background: where its output goes, and its task id.
    static func backgroundBash(toolUseID: String, taskID: String, outputFile: String) -> String {
        #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"\#(toolUseID)","type":"tool_result","content":"Command running in background with ID: \#(taskID). Output is being written to: \#(outputFile). You will be notified when it completes.","is_error":false}]},"parent_tool_use_id":null,"tool_use_result":{"backgroundTaskId":"\#(taskID)"}}"#
    }

    /// The Bash tool result of a foreground command Claude Code moved to the background on its timeout (#616).
    static func movedToBackground(toolUseID: String, taskID: String, outputFile: String) -> String {
        #"{"type":"user","message":{"role":"user","content":[{"tool_use_id":"\#(toolUseID)","type":"tool_result","content":"Command did not complete within its 600s timeout and was moved to the background (ID: \#(taskID)). Output is being written to: \#(outputFile). You will be notified when it completes. If it is still running after 30m in the background, it will be stopped and you will be notified.","is_error":false}]},"parent_tool_use_id":null,"tool_use_result":{"stdout":"","stderr":"","interrupted":false,"isImage":false,"noOutputExpected":false,"backgroundTaskId":"\#(taskID)","timedOutAfterMs":600000}}"#
    }

    /// The sign-in link `claude auth login` prints.
    static let loginURL = "https://claude.ai/oauth/authorize?code=true&client_id=fake&state=s1"
    /// The link `claude auth login` hands to `$BROWSER`: same state, its redirect is the CLI's own loopback listener.
    static let loginLoopbackURL = "https://claude.ai/oauth/authorize?code=true&client_id=fake&redirect_uri=http%3A%2F%2Flocalhost%3A54545%2Fcallback&state=s1"
    /// What `claude auth login --claudeai` prints before it waits for the browser.
    static let loginOpening = ["Opening your browser to sign in...", "If the browser didn't open, visit: \(loginURL)"]

    /// The `system/init` line; `slashCommands` is its `slash_commands` list (names need no JSON escaping).
    static func initialize(sessionID: String = "@SESSION@", slashCommands: [String] = ["compact"]) -> String {
        let commands = slashCommands.map { #""\#($0)""# }.joined(separator: ",")
        return #"{"type":"system","subtype":"init","session_id":"\#(sessionID)","model":"claude-test","cwd":"/work","permissionMode":"default","slash_commands":[\#(commands)],"claude_code_version":"9.9.9"}"#
    }

    static func text(_ text: String, messageID: String = "msg_1") -> String {
        #"{"type":"assistant","message":{"id":"\#(messageID)","role":"assistant","content":[{"type":"text","text":"\#(text)"}]},"parent_tool_use_id":null}"#
    }

    static func toolUse(id: String, command: String, messageID: String = "msg_1") -> String {
        #"{"type":"assistant","message":{"id":"\#(messageID)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"Bash","input":{"command":"\#(command)"}}]},"parent_tool_use_id":null}"#
    }

    /// An assistant `tool_use` of any tool: `input` is its JSON object as written.
    static func toolUse(id: String, name: String, input: String, messageID: String = "msg_1") -> String {
        #"{"type":"assistant","message":{"id":"\#(messageID)","role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":\#(input)}]},"parent_tool_use_id":null}"#
    }

    static func permission(requestID: String, toolUseID: String, command: String) -> String {
        #"{"type":"control_request","request_id":"\#(requestID)","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"\#(command)"},"tool_use_id":"\#(toolUseID)"}}"#
    }

    static func toolResult(toolUseID: String, content: String) -> String {
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(toolUseID)","content":"\#(content)","is_error":false}]},"parent_tool_use_id":null}"#
    }

    /// A `tool_result` whose content is a list (#318): a text block, then an image block of `png` (base64), as Claude
    /// records an MCP tool's image answer (`browser_screenshot`, `simulator_screenshot`).
    static func imageToolResult(toolUseID: String, text: String, png: Data, isError: Bool = false) -> String {
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(toolUseID)","content":[{"type":"text","text":"\#(text)"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(png.base64EncodedString())"}}],"is_error":\#(isError)}]},"parent_tool_use_id":null}"#
    }

    static func result(_ text: String) -> String {
        #"{"type":"result","subtype":"success","is_error":false,"result":"\#(text)","duration_ms":5,"total_cost_usd":0}"#
    }

    /// The result of a turn a background task's notification woke the idle agent for (`origin.kind` "task-notification", #484).
    static func wokenResult(_ text: String, isError: Bool = false) -> String {
        #"{"type":"result","subtype":"success","is_error":\#(isError),"result":"\#(text)","duration_ms":5,"total_cost_usd":0,"origin":{"kind":"task-notification","producer":"session-task"}}"#
    }

    /// `wokenResult` naming the prompts it answered (`user_message_uuids`): a prompt Claude folded into a notification's
    /// turn (#992). `@PROMPT@` is the prompt the daemon just sent.
    static func absorbedResult(_ text: String, prompts: [String] = ["@PROMPT@"]) -> String {
        let list = prompts.map { #""\#($0)""# }.joined(separator: ",")
        return wokenResult(text).dropLast() + #","user_message_uuids":[\#(list)]}"#
    }

    /// A turn that failed with `text`, as `claude -p` reports an API error (an expired login, say).
    static func errorResult(_ text: String) -> String {
        #"{"type":"result","subtype":"success","is_error":true,"result":"\#(text)","duration_ms":5,"total_cost_usd":0}"#
    }

    /// A turn Claude finished normally (`terminal_reason` "completed", `stop_reason` "end_turn", no API error) yet
    /// flagged `is_error` because its process kept an earlier entry in `errors` (#1465): the shape seen live, trimmed.
    /// `terminal` and `stop` vary the two fields that tell it from a real failure.
    static func completedFlaggedResult(_ text: String, terminal: String = "completed", stop: String = "end_turn") -> String {
        #"{"type":"result","subtype":"success","is_error":true,"api_error_status":null,"errors":["[ede_diagnostic] earlier"],"permission_denials":[],"stop_reason":"\#(stop)","terminal_reason":"\#(terminal)","result":"\#(text)","duration_ms":5,"total_cost_usd":0}"#
    }

    /// A `rate_limit_event` in the shape Claude prints (`resetsAt` in epoch seconds); `status` "allowed" is the usual one.
    static func rateLimit(status: String, type: String, resetsAt: Int) -> String {
        #"{"type":"rate_limit_event","rate_limit_info":{"status":"\#(status)","resetsAt":\#(resetsAt),"rateLimitType":"\#(type)","overageStatus":"rejected","isUsingOverage":false},"session_id":"@SESSION@"}"#
    }

    /// A turn that failed on a usage limit: `text` as its result and, when given, `status` as its `api_error_status`.
    /// `text` is JSON-escaped.
    static func limitResult(text: String, status: Int?) -> String {
        let encoded = String(decoding: (try? JSONEncoder().encode(text)) ?? Data(#""""#.utf8), as: UTF8.self)
        let apiStatus = status.map { #","api_error_status":\#($0)"# } ?? ""
        return #"{"type":"result","subtype":"success","is_error":true,"result":\#(encoded)\#(apiStatus),"duration_ms":5,"total_cost_usd":0}"#
    }

    /// A `rate_limit_event` carrying the `unifiedWindows` Claude prints on every event (allowed ones included).
    /// A window is `(utilization, resetsAt epoch seconds)`; nil leaves it out (both nil leaves `unifiedWindows` out).
    static func rateLimit(
        status: String, type: String, resetsAt: Int, fiveHour: (Double, Int)?, sevenDay: (Double, Int)?
    ) -> String {
        var windows: [String] = []
        if let fiveHour { windows.append(#""five_hour":{"utilization":\#(fiveHour.0),"resetsAt":\#(fiveHour.1)}"#) }
        if let sevenDay { windows.append(#""seven_day":{"utilization":\#(sevenDay.0),"resetsAt":\#(sevenDay.1)}"#) }
        let unified = windows.isEmpty ? "" : #","unifiedWindows":{\#(windows.joined(separator: ","))}"#
        return #"{"type":"rate_limit_event","rate_limit_info":{"status":"\#(status)","resetsAt":\#(resetsAt),"rateLimitType":"\#(type)","isUsingOverage":false\#(unified)},"session_id":"@SESSION@"}"#
    }

    /// An assistant text message with token usage (`parent` makes it a subagent's).
    static func assistantUsage(
        input: Int, cacheRead: Int, cacheCreation: Int, output: Int, parent: String? = nil,
        model: String = "claude-test", messageID: String = "msg_1"
    ) -> String {
        let parentJSON = parent.map { #""\#($0)""# } ?? "null"
        return #"{"type":"assistant","message":{"id":"\#(messageID)","model":"\#(model)","role":"assistant","content":[{"type":"text","text":"hi"}],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":\#(cacheCreation),"cache_read_input_tokens":\#(cacheRead),"output_tokens":\#(output)}},"parent_tool_use_id":\#(parentJSON)}"#
    }

    /// A successful turn result whose `modelUsage` names `model` with `contextWindow`.
    static func result(contextWindow: Int, model: String = "claude-test") -> String {
        #"{"type":"result","subtype":"success","is_error":false,"result":"ok","duration_ms":5,"total_cost_usd":0,"modelUsage":{"\#(model)":{"inputTokens":1,"contextWindow":\#(contextWindow)}}}"#
    }

    /// The payload of an `initialize` answer (give it to `#control`): the model catalog, the current permission mode and,
    /// with `plan`, the account's `subscriptionType`, and with `commands` the slash command list (nil leaves it out). A
    /// command named in `details` gets that detail's description and hint, the others empty strings (as Claude sends).
    static func initializeResponse(
        models: [ModelInfo], mode: String, plan: String? = nil, commands: [String]? = nil, details: [SlashCommandDetail] = []
    ) -> String {
        let list: [JSONValue] = models.map { model in
            var object: [String: JSONValue] = ["value": .string(model.value), "displayName": .string(model.displayName)]
            if let resolved = model.resolvedModel { object["resolvedModel"] = .string(resolved) }
            if let description = model.description { object["description"] = .string(description) }
            if let levels = model.effortLevels { object["supportedEffortLevels"] = .array(levels.map(JSONValue.string)) }
            return .object(object)
        }
        var payload: [String: JSONValue] = ["models": .array(list), "current_permission_mode": .string(mode)]
        if let commands {
            payload["commands"] = .array(commands.map { name in
                let detail = details.first { $0.name == name }
                return .object([
                    "name": .string(name), "description": .string(detail?.description ?? ""), "argumentHint": .string(detail?.argumentHint ?? ""),
                ])
            })
        }
        if let plan { payload["account"] = .object(["email": .string("a@example.com"), "subscriptionType": .string(plan)]) }
        return json(.object(payload))
    }

    /// The payload of a `get_settings` answer (give it to `#control`).
    static func settingsResponse(model: String?, effort: String?) -> String {
        var applied: [String: JSONValue] = [:]
        if let model { applied["model"] = .string(model) }
        if let effort { applied["effort"] = .string(effort) }
        return json(.object(["applied": .object(applied), "effective": .object([:]), "sources": .object([:])]))
    }

    /// One JSON line (sorted keys), e.g. a hand-shaped `#control` payload.
    static func json(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self)
    }

    static let interrupted = #"{"type":"result","subtype":"error_during_execution","is_error":true,"duration_ms":5,"total_cost_usd":0}"#

    /// One complete text turn answering one prompt.
    static func textTurn(sessionID: String = "@SESSION@", reply: String) -> [String] {
        ["#await", initialize(sessionID: sessionID), text(reply), result(reply)]
    }

    /// An assistant text message whose request held `context` tokens and wrote `written` of them to the prompt cache with
    /// `ttl` ("1h" or "5m"; `usage.cache_creation`, as Claude Code 2.1.316 reports it).
    static func cachedReply(_ text: String = "hi", context: Int, ttl: String, written: Int = 1000, messageID: String = "msg_1") -> String {
        let hour = ttl == "1h" ? written : 0
        let fiveMinutes = ttl == "5m" ? written : 0
        let usage = #"{"input_tokens":1,"cache_creation_input_tokens":\#(written),"cache_read_input_tokens":\#(context - written - 2),"output_tokens":1,"cache_creation":{"ephemeral_1h_input_tokens":\#(hour),"ephemeral_5m_input_tokens":\#(fiveMinutes)}}"#
        return #"{"type":"assistant","message":{"id":"\#(messageID)","model":"claude-test","role":"assistant","content":[{"type":"text","text":"\#(text)"}],"usage":\#(usage)},"parent_tool_use_id":null}"#
    }

    /// A main-thread `compact_boundary` (`/compact`'s, `trigger` manual) from `pre` to `post` tokens.
    static func compactBoundary(uuid: String, pre: Int, post: Int) -> String {
        #"{"type":"system","subtype":"compact_boundary","session_id":"@SESSION@","uuid":"\#(uuid)","compact_metadata":{"trigger":"manual","pre_tokens":\#(pre),"post_tokens":\#(post)},"parent_tool_use_id":null}"#
    }

    /// The summary Claude Code continues from after a compaction (dropped by the adapter).
    static let compactSummary = #"{"type":"user","message":{"role":"user","content":"This session is being continued from a previous conversation."},"isSynthetic":true,"parent_tool_use_id":null}"#
}
