import Foundation
import Testing

/// A zsh stand-in for `percolator-sim-worker`: reads one JSON request per line, answers `hello` with the capability list,
/// logs `axSet` to `log()`, exits 9 on `crashOnOp`, goes silent (no reply) on `hangOnOp`.
/// JSON is parsed with /usr/bin/python3 (Xcode command line tools).
final class FakeSimWorker: Sendable {
    let executable: URL
    private let logURL: URL
    private let directory: URL

    init(capabilities: [String], crashOnOp: String? = nil, hangOnOp: String? = nil) throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "fake-sim-worker-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        directory = dir
        logURL = dir.appending(path: "log")
        executable = dir.appending(path: "percolator-sim-worker")
        let caps = capabilities.joined(separator: ",")
        let crash = crashOnOp ?? "__never__"
        let hang = hangOnOp ?? "__never__"
        let script = """
        #!/bin/zsh
        LOG='\(logURL.path)'
        print -r -- "launch $1" >> "$LOG"
        while IFS= read -r line; do
          parsed=$(print -r -- "$line" | /usr/bin/python3 -c 'import sys,json;d=json.load(sys.stdin);a=d.get("args",{});print(d["id"],d["op"],a.get("key","-"),a.get("value","-"))')
          set -- ${=parsed}
          id=$1 op=$2
          print -r -- "recv $op" >> "$LOG"
          if [[ "$op" == '\(crash)' ]]; then exit 9; fi
          if [[ "$op" == '\(hang)' ]]; then continue; fi
          if [[ "$op" == hello ]]; then
            print -r -- "{\\"id\\":$id,\\"ok\\":true,\\"result\\":{\\"capabilities\\":\\"\(caps)\\"}}"
          elif [[ "$op" == axSet ]]; then
            print -r -- "axSet $3 $4" >> "$LOG"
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
