import Foundation
import Testing

/// A zsh stand-in for `percolator-sim-worker`: reads one JSON request per line, answers `hello` with the capability list,
/// logs `axSet` to `log()`, exits 9 on `crashOnOp`, goes silent (no reply) on `hangOnOp` and every op in `hangOnOps`.
/// `frame` replies ok, or ok:false "framebuffer busy" when its args carry `"busy":"1"` (a worker-reported wedge signal).
/// `zsh -f`: no user startup files (hermetic, ~8 ms startup).
/// JSON fields are extracted with zsh parameter expansion (flat one-line objects as `SimWorkerClient` encodes them).
/// `events` maps an op to raw unsolicited lines (no `id`) printed before that op's reply.
/// `neverReads` makes the child sleep without reading stdin (fills the pipe).
final class FakeSimWorker: Sendable {
    let executable: URL
    private let logURL: URL
    private let directory: URL

    init(capabilities: [String], crashOnOp: String? = nil, hangOnOp: String? = nil, hangOnOps: [String] = [],
         neverReads: Bool = false, helloExtras: [String: String] = [:],
         events: [String: [String]] = [:]) throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fake-sim-worker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        directory = dir
        logURL = dir.appending(path: "log")
        executable = dir.appending(path: "percolator-sim-worker")
        let caps = capabilities.joined(separator: ",")
        // Extra hello result keys (e.g. `reason.axSettings`), sorted; plain text only (no quotes or backslashes).
        let extras = helloExtras.sorted { $0.key < $1.key }.map { ",\\\"\($0.key)\\\":\\\"\($0.value)\\\"" }.joined()
        let crash = crashOnOp ?? "__never__"
        let hangs = ([hangOnOp ?? "__never__"] + hangOnOps).map { "'\($0)'" }.joined(separator: " ")
        // Unsolicited lines printed BEFORE the reply to an op (raw JSON; no `$`, backticks or backslashes).
        let eventBlock = events.sorted { $0.key < $1.key }.map { op, lines in
            let prints = lines.map { "  print -r -- \"\($0.replacingOccurrences(of: "\"", with: "\\\""))\"" }.joined(separator: "\n")
            return "if [[ \"$op\" == '\(op)' ]]; then\n\(prints)\nfi"
        }.joined(separator: "\n")
        let reads = neverReads ? "sleep 600\nexit 0\n" : ""
        let script = """
        #!/bin/zsh -f
        LOG='\(logURL.path)'
        hangs=(\(hangs))
        print -r -- "launch $1" >> "$LOG"
        \(reads)
        while IFS= read -r line; do
          id=${${line#*\\"id\\":}%%[,\\}]*}
          op=${${line#*\\"op\\":\\"}%%\\"*}
          if [[ "$line" == *'"key":"'* ]]; then key=${${line#*\\"key\\":\\"}%%\\"*}; else key=-; fi
          if [[ "$line" == *'"value":"'* ]]; then value=${${line#*\\"value\\":\\"}%%\\"*}; else value=-; fi
          print -r -- "recv $op" >> "$LOG"
          if [[ "$op" == '\(crash)' ]]; then exit 9; fi
          if (( ${hangs[(Ie)$op]} )); then continue; fi
          \(eventBlock)
          if [[ "$op" == hello ]]; then
            print -r -- "{\\"id\\":$id,\\"ok\\":true,\\"result\\":{\\"capabilities\\":\\"\(caps)\\"\(extras)}}"
          elif [[ "$op" == frame ]]; then
            if [[ "$line" == *'"busy":"1"'* ]]; then
              print -r -- "{\\"id\\":$id,\\"ok\\":false,\\"message\\":\\"framebuffer busy\\"}"
            else
              print -r -- "{\\"id\\":$id,\\"ok\\":true}"
            fi
          elif [[ "$op" == axSet ]]; then
            print -r -- "axSet $key $value" >> "$LOG"
            print -r -- "{\\"id\\":$id,\\"ok\\":true}"
          else
            print -r -- "{\\"id\\":$id,\\"ok\\":false,\\"message\\":\\"unknown op\\"}"
          fi
        done
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    /// Polls the log (bounded) until it contains `text`; records an issue on timeout.
    func waitForLog(containing text: String, timeout: Duration = .seconds(10), sourceLocation: SourceLocation = #_sourceLocation) async {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !log().contains(text) {
            if ContinuousClock.now >= deadline {
                Issue.record("timed out waiting for \"\(text)\" in the worker log", sourceLocation: sourceLocation)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func log() -> String { (try? String(contentsOf: logURL, encoding: .utf8)) ?? "" }
    var launchCount: Int { log().split(separator: "\n").filter { $0.hasPrefix("launch ") }.count }
}
