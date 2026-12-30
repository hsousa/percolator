import Foundation
import PercolatorProtocol
@testable import PercolatorCore

/// One fake panel program for every panel test (`FakeExecutable`: one script text, one scan). It records what it got
/// (stdin, `PERCOLATOR_*` environment, working directory, a run count) in `$PANEL_TEST_DIR`, then behaves as files
/// there say: `stderr` goes to standard error, `hang` makes it sleep until killed (`hang-refresh`: only a `refresh` run), `big` prints 2 MB, `out.json` is
/// printed, `status` is the exit status. A `callback` or `detail` run (#1424) appends its stdin to `seen.all`, waits while
/// `gate` exists, then exits with `callback-status` when there is one, else prints `callback.json` when there is one. An
/// `image` run (#1663) prints `image.json` when there is one.
enum PanelFake {
    static let script = #"""
    #!/bin/sh
    t="$PANEL_TEST_DIR"
    cat > "$t/seen.json"
    if grep -qE '"kind":"(callback|detail)"' "$t/seen.json"; then
      cat "$t/seen.json" >> "$t/seen.all"; echo >> "$t/seen.all"
      echo run >> "$t/callbacks"
      while [ -f "$t/gate" ]; do sleep 0.02; done
      [ -f "$t/callback-status" ] && exit "$(cat "$t/callback-status")"
      [ -f "$t/callback.json" ] && { cat "$t/callback.json"; exit 0; }
    else
      cat "$t/seen.json" >> "$t/seen.all"; echo >> "$t/seen.all"
    fi
    if grep -q '"kind":"image"' "$t/seen.json" && [ -f "$t/image.json" ]; then cat "$t/image.json"; exit 0; fi
    env | grep '^PERCOLATOR_' | LC_ALL=C sort > "$t/seen.env"
    pwd -P > "$t/seen.cwd"
    echo run >> "$t/runs"
    [ -f "$t/stderr" ] && cat "$t/stderr" >&2
    [ -f "$t/hang" ] && exec sleep 600
    [ -f "$t/hang-refresh" ] && grep -q '"kind":"refresh"' "$t/seen.json" && exec sleep 600
    [ -f "$t/big" ] && head -c 2000000 /dev/zero | tr '\0' 'a'
    [ -f "$t/out.json" ] && cat "$t/out.json"
    exit "$(cat "$t/status" 2>/dev/null || echo 0)"
    """#

    /// Every verb that needs declaring (#1478), as a JSON list's items.
    static let allCapabilities = PanelCommand.Verb.allCases.filter(\.needsCapability).map { "\"\($0.rawValue)\"" }.joined(separator: ",")

    static let manifest = #"{"panelAPI":1,"capabilities":[\#(allCapabilities)],"title":"Fake","run":"./run","props":{"limit":10,"repo":"x"}}"#

    /// A tree whose empty state's title is `title`.
    static func tree(_ title: String) -> String {
        #"{"panelAPI":1,"body":{"kind":"empty","title":"\#(title)"}}"#
    }

    /// Makes `folder` a panel running the fake (`manifest` as its `panel.json`).
    static func install(at folder: URL, manifest: String = manifest) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: folder.appending(path: PanelManifest.fileName))
        try FakeExecutable.install(script, at: folder.appending(path: "run"))
    }

    /// The daemon environment the runner passes: ours without any `PERCOLATOR_*` (the session running the tests may set
    /// some), plus `PANEL_TEST_DIR`.
    static func environment(_ data: URL) -> @Sendable () async -> [String: String] {
        {
            ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("PERCOLATOR_") }
                .merging(["PANEL_TEST_DIR": data.path]) { _, test in test }
        }
    }

    static func write(_ text: String, _ name: String, in data: URL) throws {
        try Data(text.utf8).write(to: data.appending(path: name))
    }

    /// The `event` of every run so far, in order.
    static func events(in data: URL) -> [JSONValue] {
        let text = (try? String(contentsOf: data.appending(path: "seen.all"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { line in
            (try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)))?["event"]
        }
    }

    static func callbacks(in data: URL) -> Int {
        ((try? String(contentsOf: data.appending(path: "callbacks"), encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    static func runs(in data: URL) -> Int {
        ((try? String(contentsOf: data.appending(path: "runs"), encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    /// A Trash in `folder`: what is thrown away moves there under its name.
    static func trash(into folder: URL) -> @Sendable (URL) throws -> Void {
        { url in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: folder.appending(path: url.lastPathComponent))
        }
    }

    static func title(_ tree: PanelTree?) -> String? {
        guard case .empty(let empty)? = tree?.body else { return nil }
        return empty.title
    }
}
