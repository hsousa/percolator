import Foundation
import PercolatorProtocol
@testable import PercolatorCore

/// A stand-in `codex` executable that replays recorded `codex app-server` runs (`Fixtures/codex/*.jsonl`, never edited:
/// `scenario(_:)` turns a recording into steps at replay time). Each launch takes the next queued scenario and logs its
/// arguments, `CODEX_HOME`, working directory, pid and every stdin line, so tests drive Codex turns without tokens.
///
/// Steps, one per line: a printed line (one JSON-RPC message, verbatim except that `@ID:<method>@` becomes the id of
/// the last `<method>` request read, quoted as it came); `#read` reads one stdin line and logs it; `#request METHOD`
/// reads one line (the daemon's `METHOD` request), logs it and keeps its top-level `id` for `@ID:METHOD@` (both read
/// whatever the key order); a line whose top-level `method` isn't METHOD fails the fake (stderr, exit 98); `#sleep S`;
/// `#waitfile NAME` waits until `NAME` exists in the fake's directory (`touch(_:)`, a test releasing it), or exits 1 once orphaned (a killed test run); `#stderr TEXT`; `#exit N`; `#hang` logs stdin until it closes, then exits 0;
/// `#mkhome NAME` creates `$CODEX_HOME/NAME` (Codex writing its home);
/// `#serve METHOD NAME` answers every later `METHOD` request (other lines are only logged) with the current text of file
/// `NAME` in the fake's directory (`answer(_:with:)`; a request whose line contains the text `answer(_:when:with:)` set
/// gets that answer instead), `@ID@` becoming that request's id, until stdin closes. After the last step the fake idles,
/// logging stdin, until stdin closes. `codex --version` prints `codex-cli 0.165.0` (or `version(_:)`'s text) and
/// `codex app-server --help` the subcommand's usage (or, after `withoutAppServer()`, the top-level usage a codex without
/// it prints); neither uses a scenario.
struct FakeCodex {
    let directory: URL

    var executable: URL { directory.appending(path: "codex") }
    /// Must be in the launched process's environment.
    var environment: [String: String] { ["FAKE_CODEX_DIR": directory.path] }

    static let script = #"""
    #!/bin/zsh -f
    dir=$FAKE_CODEX_DIR
    if [[ $1 == --version ]]; then
      if [[ -f $dir/version ]]; then print -r -- "$(<$dir/version)"; else print -r -- 'codex-cli 0.165.0'; fi
      exit 0
    fi
    if [[ $1 == app-server && $2 == --help ]]; then
      if [[ -f $dir/no-app-server ]]; then print -r -- 'Usage: codex [OPTIONS] [PROMPT]'
      else print -r -- 'Usage: codex app-server [OPTIONS] [COMMAND]'; print -r -- '      --listen <URL>'; fi
      exit 0
    fi
    { print -r -- '--- launch'; for arg in "$@"; do print -r -- "$arg"; done } >> "$dir/argv.log"
    { print -r -- '--- launch'; [[ -n ${CODEX_HOME-} ]] && print -r -- "CODEX_HOME=$CODEX_HOME" } >> "$dir/env.log"
    print -r -- "$PWD" >> "$dir/cwd.log"
    print -r -- $$ >> "$dir/pid.log"
    # Claimed by rename: of two launches racing for the head, the loser takes the next one.
    while true; do
      scenarios=("$dir"/*.scenario(N))
      (( $#scenarios )) || { print -u2 "fake codex: no scenario queued"; exit 97 }
      scenario=$scenarios[1]
      mv "$scenario" "$scenario.used" 2>/dev/null && break
    done
    exec 3< "$scenario.used"
    typeset -A ids
    # REPLY = the raw text of top-level key $2's value in JSON line $1 (a string keeps its quotes), '' when absent.
    toplevel() {
      setopt localoptions nomultibyte
      local s=$1 key=$2 tok
      local -i depth=0 i=1 j n=${#1}
      REPLY=''
      while (( i <= n )); do
        case $s[i] in
          '"')
            j=i+1
            while (( j <= n )) && [[ $s[j] != '"' ]]; do [[ $s[j] == '\' ]] && j+=1; j+=1; done
            tok=$s[i,j]; i=j+1
            (( depth == 1 )) || continue
            while [[ $s[i] == [[:space:]] ]]; do i+=1; done
            [[ $s[i] == ':' && $tok == "\"$key\"" ]] || continue
            i+=1
            while [[ $s[i] == [[:space:]] ]]; do i+=1; done
            if [[ $s[i] == '"' ]]; then
              j=i+1
              while (( j <= n )) && [[ $s[j] != '"' ]]; do [[ $s[j] == '\' ]] && j+=1; j+=1; done
              REPLY=$s[i,j]
            else
              REPLY=${s[i,n]%%[,\}\][:space:]]*}
            fi
            return 0 ;;
          '{'|'[') depth+=1; i+=1 ;;
          '}'|']') depth=depth-1; i+=1 ;;
          *) i+=1 ;;
        esac
      done
      return 1
    }
    while IFS= read -r -u 3 step; do
      case $step in
        '#read') IFS= read -r input || exit 0; print -r -- "$input" >> "$dir/stdin.log" ;;
        '#request '*)
          want=${step#'#request '}
          # The daemon's pre-turn account check, where the script doesn't expect one, finds the account signed in.
          while true; do
            IFS= read -r input || exit 0; print -r -- "$input" >> "$dir/stdin.log"
            toplevel "$input" method
            [[ $want != account/read && $REPLY == '"account/read"' ]] || break
            toplevel "$input" id
            print -r -- "{\"id\":$REPLY,\"result\":{\"account\":{\"type\":\"chatgpt\",\"email\":\"fake@example.com\",\"planType\":\"plus\"},\"requiresOpenaiAuth\":true}}"
          done
          toplevel "$input" method
          if [[ $REPLY != "\"$want\"" ]]; then print -r -u2 -- "fake codex: expected a $want request, read: $input"; exit 98; fi
          toplevel "$input" id
          ids[$want]=$REPLY ;;
        '#hang') while IFS= read -r input; do print -r -- "$input" >> "$dir/stdin.log"; done; exit 0 ;;
        '#serve '*)
          rest=${step#'#serve '}; want=${rest%% *}; file=$dir/${rest#* }
          while IFS= read -r input; do
            print -r -- "$input" >> "$dir/stdin.log"
            toplevel "$input" method
            [[ $REPLY == "\"$want\"" ]] || continue
            toplevel "$input" id
            answer=$(<$file)
            if [[ -f $file.when && -f $file.then && $input == *"$(<$file.when)"* ]]; then answer=$(<$file.then); fi
            print -r -- "${answer//@ID@/$REPLY}"
          done
          exit 0 ;;
        '#sleep '*) sleep ${step#'#sleep '} ;;
        # A killed test run never touches the file: once reparented (ppid 1) the fake ends instead of looping forever.
        '#waitfile '*) zmodload zsh/system; while [[ ! -e $dir/${step#'#waitfile '} ]]; do (( sysparams[ppid] != 1 )) || exit 1; sleep 0.05; done ;;
        '#stderr '*) print -r -u2 -- "${step#'#stderr '}" ;;
        '#mkhome '*) mkdir -p "$CODEX_HOME/${step#'#mkhome '}" ;;
        '#exit '*) exit ${step#'#exit '} ;;
        *)
          line=$step
          for method in ${(k)ids}; do line=${line//"@ID:$method@"/$ids[$method]}; done
          print -r -- "$line" ;;
      esac
    done
    # Past the script's end: the probe's last read (`config/read`) is refused when no scenario answers it, never left to time out.
    while IFS= read -r input; do
      print -r -- "$input" >> "$dir/stdin.log"
      toplevel "$input" method
      [[ $REPLY == '"config/read"' ]] || continue
      toplevel "$input" id
      print -r -- "{\"id\":$REPLY,\"error\":{\"code\":-32601,\"message\":\"unscripted\"}}"
    done
    """#

    static func make(in parent: URL) throws -> FakeCodex {
        let directory = parent.appending(path: "fake-codex-\(UUID().uuidString.prefix(6).lowercased())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fake = FakeCodex(directory: directory)
        try FakeExecutable.install(script, at: fake.executable)
        return fake
    }

    /// What `codex --version` prints from now on.
    func version(_ text: String) throws {
        try text.write(to: directory.appending(path: "version"), atomically: true, encoding: .utf8)
    }

    /// From now on `codex app-server --help` answers as a codex without the subcommand does.
    func withoutAppServer() throws {
        try touch("no-app-server")
    }

    /// Creates `name` in the fake's directory, releasing a `#waitfile name` step.
    func touch(_ name: String) throws {
        try Data().write(to: directory.appending(path: name))
    }

    /// What a `#serve METHOD name` step answers from now on: one JSON-RPC line, `@ID@` standing for the request's id.
    func answer(_ name: String, with line: String) throws {
        try line.write(to: directory.appending(path: name), atomically: true, encoding: .utf8)
    }

    /// What a `#serve METHOD name` step answers, from now on, to a request whose line contains `text` (other requests
    /// still get `answer(_:with:)`'s line).
    func answer(_ name: String, when text: String, with line: String) throws {
        try line.write(to: directory.appending(path: "\(name).then"), atomically: true, encoding: .utf8)
        try text.write(to: directory.appending(path: "\(name).when"), atomically: true, encoding: .utf8)
    }

    /// Whether launch `index`'s process (by its logged pid) has gone.
    func launchHasExited(_ index: Int) -> Bool {
        guard launchPIDs().indices.contains(index) else { return false }
        return kill(launchPIDs()[index], 0) != 0
    }

    /// Queues `steps` for the next launch (launches consume scenarios in the order queued).
    func enqueue(_ steps: [String]) throws {
        let queued = (try FileManager.default.contentsOfDirectory(atPath: directory.path)).filter { $0.contains(".scenario") }.count
        let name = String(format: "%03d.scenario", queued + 1)
        try (steps.joined(separator: "\n") + "\n").write(to: directory.appending(path: name), atomically: true, encoding: .utf8)
    }

    /// Queues one launch of a recorded scenario (`scenario(_:launch:dropping:)`).
    func enqueue(fixture name: String, launch: Int = 0, dropping: Set<String> = []) throws {
        try enqueue(Self.scenario(name, launch: launch, dropping: dropping))
    }

    /// The steps that replay launch `launch` (counted by its `initialize`, from 0) of the recording `name`: the server's
    /// lines are printed, each client request becomes `#request <method>` (its answer gets the id the daemon sent), and
    /// every other client line (a notification, an answer to a server request) a `#read`. Requests in `dropping` (the
    /// recorder's own reads the daemon doesn't make, such as `account/read`) are left out with their answers.
    static func scenario(_ name: String, launch: Int = 0, dropping: Set<String> = []) throws -> [String] {
        let text = try String(contentsOf: CodexFixtures.directory.appending(path: "\(name).jsonl"), encoding: .utf8)
        var launches: [[(direction: String, message: String)]] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let (direction, message) = try split(String(line))
            if direction == "out", method(of: message) == CodexWire.initialize { launches.append([]) }
            guard !launches.isEmpty else { continue }
            launches[launches.count - 1].append((direction, message))
        }
        guard launches.indices.contains(launch) else { throw CocoaError(.fileReadCorruptFile) }
        var methods: [String: String] = [:]
        var dropped: Set<String> = []
        var steps: [String] = []
        for (direction, message) in launches[launch] {
            let id = topLevelID(of: message)
            let method = method(of: message)
            if direction == "out" {
                if let method, let id {
                    if dropping.contains(method) {
                        dropped.insert(id)
                        continue
                    }
                    methods[id] = method
                    steps.append("#request \(method)")
                } else {
                    steps.append("#read")
                }
            } else if method == nil, let id, let requestMethod = methods[id] ?? (dropped.contains(id) ? "" : nil) {
                guard !requestMethod.isEmpty, let range = topLevelValueRange("id", in: message) else { continue }
                // An answer to the daemon's request: its recorded id becomes the one the daemon sent.
                steps.append(message.replacingCharacters(in: range, with: "@ID:\(requestMethod)@"))
            } else {
                steps.append(message)
            }
        }
        return steps
    }

    /// A recorded line's direction and its `msg` text, kept byte for byte.
    private static func split(_ line: String) throws -> (String, String) {
        for direction in ["in", "out"] {
            let prefix = #"{"dir":"\#(direction)","msg":"#
            if line.hasPrefix(prefix), line.hasSuffix("}") {
                return (direction, String(line.dropFirst(prefix.count).dropLast()))
            }
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    private static func method(of message: String) -> String? {
        (try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any])?["method"] as? String
    }

    /// A message's top-level `id`, as its text (a string keeps its quotes), wherever the key sits.
    static func topLevelID(of message: String) -> String? {
        topLevelValueRange("id", in: message).map { String(message[$0]) }
    }

    /// Where the value of the top-level `key` of one JSON object's text is (a string, number or literal; nil for an
    /// object or array value, or when absent), so a recorded line can be re-addressed without touching its other bytes.
    static func topLevelValueRange(_ key: String, in message: String) -> Range<String.Index>? {
        let bytes = Array(message.utf8)
        var depth = 0
        var index = 0
        /// The end (exclusive) of the string starting at `start`'s quote.
        func stringEnd(_ start: Int) -> Int {
            var cursor = start + 1
            while cursor < bytes.count, bytes[cursor] != UInt8(ascii: "\"") {
                cursor += bytes[cursor] == UInt8(ascii: "\\") ? 2 : 1
            }
            return min(cursor + 1, bytes.count)
        }
        func skipSpace(_ cursor: inout Int) {
            while cursor < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[cursor]) { cursor += 1 }
        }
        let wanted = Array("\"\(key)\"".utf8)
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "\""):
                let end = stringEnd(index)
                let token = bytes[index ..< end]
                index = end
                guard depth == 1 else { continue }
                var cursor = index
                skipSpace(&cursor)
                guard cursor < bytes.count, bytes[cursor] == UInt8(ascii: ":"), Array(token) == wanted else { continue }
                cursor += 1
                skipSpace(&cursor)
                guard cursor < bytes.count, bytes[cursor] != UInt8(ascii: "{"), bytes[cursor] != UInt8(ascii: "[") else { return nil }
                var valueEnd = cursor
                if bytes[cursor] == UInt8(ascii: "\"") {
                    valueEnd = stringEnd(cursor)
                } else {
                    while valueEnd < bytes.count, !Array(",}] \t\r\n".utf8).contains(bytes[valueEnd]) { valueEnd += 1 }
                }
                let utf8 = message.utf8
                return utf8.index(utf8.startIndex, offsetBy: cursor) ..< utf8.index(utf8.startIndex, offsetBy: valueEnd)
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                index += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                index += 1
            default:
                index += 1
            }
        }
        return nil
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

    /// The `CODEX_HOME` each launch had (nil: unset).
    func launchCodexHomes() -> [String?] {
        let complete = launchPIDs().count
        guard let log = try? String(contentsOf: directory.appending(path: "env.log"), encoding: .utf8) else { return [] }
        return log.components(separatedBy: "--- launch\n").dropFirst().map { block in
            block.split(separator: "\n").first { $0.hasPrefix("CODEX_HOME=") }.map { String($0.dropFirst("CODEX_HOME=".count)) }
        }.prefix(complete).map { $0 }
    }

    /// The working directory of each launch so far.
    func launchDirectories() -> [String] {
        guard let log = try? String(contentsOf: directory.appending(path: "cwd.log"), encoding: .utf8) else { return [] }
        return log.split(separator: "\n").map(String.init)
    }

    /// The pid of each launch so far.
    func launchPIDs() -> [pid_t] {
        guard let log = try? String(contentsOf: directory.appending(path: "pid.log"), encoding: .utf8) else { return [] }
        return log.split(separator: "\n").compactMap { pid_t($0) }
    }

    /// Every line written to the fake's stdin so far, across launches.
    func stdinLines() -> [String] {
        guard let log = try? String(contentsOf: directory.appending(path: "stdin.log"), encoding: .utf8) else { return [] }
        // Whole lines only: a long line the fake is still writing must not count (or match) as a line yet.
        var lines = log.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        lines.removeLast()
        return lines.filter { !$0.isEmpty }
    }

    /// The stdin lines decoded, across launches (unparseable lines skipped).
    func stdinMessages() -> [JSONValue] {
        stdinLines().compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
    }

    /// The method of each request and notification written so far, in order (answers to server requests skipped).
    func sentMethods() -> [String] {
        stdinMessages().compactMap { $0["method"]?.stringValue }
    }

    /// Polls until a stdin line contains `text`, and returns it (nil once the test's time limit cancels the wait).
    func waitForStdinLine(containing text: String) async throws -> String? {
        _ = await waitFor { stdinLines().contains { $0.contains(text) } }
        return stdinLines().last { $0.contains(text) }
    }

    func configuration(arguments: [String] = ["app-server", "--listen", "stdio://"], workspace: URL) -> ProcessConfiguration {
        ProcessConfiguration(executable: executable, arguments: arguments, environment: environment, currentDirectory: workspace)
    }
}
