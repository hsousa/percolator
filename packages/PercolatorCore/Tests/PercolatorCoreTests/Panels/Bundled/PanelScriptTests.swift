import Foundation
import PercolatorPanelsKit
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The JavaScript panel runner (`percolator-panels`, ADR 0053): `render(input)` in, one tree line out; its host API
/// (`percolator.run`/`runAll`/`cache`, `console`) and how a broken script fails.
@Suite(.timeLimit(.minutes(1))) struct PanelScriptTests {
    private func run(_ source: String, stdin: Data = PrintedTree.input(), cache: URL? = nil, commands: FakeCommands = FakeCommands())
        -> PanelScript.Outcome {
        PanelScript.run(source: source, name: "/panels/test/panel.js", stdin: stdin, cache: cache, commands: commands)
    }

    private func printed(_ outcome: PanelScript.Outcome) throws -> JSONValue {
        #expect(outcome.status == 0, "\(String(decoding: outcome.error, as: UTF8.self))")
        return try JSONDecoder().decode(JSONValue.self, from: outcome.output)
    }

    private func stderr(_ outcome: PanelScript.Outcome) -> String { String(decoding: outcome.error, as: UTF8.self) }

    // MARK: - render

    @Test func renderGetsTheInputAndItsTreeIsPrintedAsOneLine() throws {
        let outcome = run("""
        function render(input) {
          return { panelAPI: 1, body: { kind: "empty", title: input.event.kind + " " + input.state.scope + " " + input.context.host } };
        }
        """, stdin: PrintedTree.input(state: ["scope": .string("mine")]))
        #expect(try printed(outcome)["body"]?["title"] == .string("open mine studio"))
        #expect(outcome.output.last == UInt8(ascii: "\n"))
        #expect(!outcome.output.dropLast().contains(UInt8(ascii: "\n")))
    }

    @Test func renderMayBeAConstArrowFunction() throws {
        let outcome = run("const render = (input) => ({ panelAPI: 1, body: { kind: \"empty\", title: \"arrow\" } });")
        #expect(try printed(outcome)["body"]?["title"] == .string("arrow"))
    }

    @Test func badOrPartialStdinReadsAsEmptyParts() throws {
        let source = """
        function render(input) {
          return { panelAPI: 1, body: { kind: "empty", title: JSON.stringify([input.event, input.state, input.props, input.context]) } };
        }
        """
        for stdin in ["garbage", "[1]", #"{"event":"open","state":[1]}"#] {
            #expect(try printed(run(source, stdin: Data(stdin.utf8)))["body"]?["title"] == .string("[{},{},{},{}]"))
        }
    }

    @Test func anAsyncRenderIsAwaited() throws {
        let outcome = run("""
        async function render(input) {
          const result = await Promise.resolve(percolator.run(["gh", "x"]));
          return { panelAPI: 1, body: { kind: "empty", title: result.stdout } };
        }
        """, commands: FakeCommands(fallback: .json("hi")))
        #expect(try printed(outcome)["body"]?["title"] == .string("hi"))
    }

    @Test func aPromiseThatNeverSettlesFails() {
        let outcome = run("function render() { return new Promise(() => {}); }")
        #expect(outcome.status == PanelScript.failureStatus)
        #expect(stderr(outcome).contains("didn't settle"))
    }

    @Test(arguments: [
        ("function render() { throw new Error(\"boom\"); }", "boom"),
        ("async function render() { throw new Error(\"later\"); }", "later"),
        ("function render( {", "SyntaxError"),
        ("const x = 1;", "doesn't define a render(input) function"),
        ("const render = 3;", "doesn't define a render(input) function"),
        ("function render() {}", "must return the view tree"),
        ("function render() { return [1]; }", "must return the view tree"),
        ("function render() { return \"{}\"; }", "must return the view tree"),
        ("function render() { const a = {}; a.a = a; return a; }", "JSON"),
    ])
    func aBrokenScriptFailsWithWhy(source: String, message: String) {
        let outcome = run(source)
        #expect(outcome.status == PanelScript.failureStatus)
        #expect(outcome.output.isEmpty)
        #expect(stderr(outcome).contains(message), "\(stderr(outcome))")
    }

    @Test func aThrownErrorNamesTheFileAndLine() {
        let outcome = run("function render() {\n  return missing.value;\n}")
        #expect(stderr(outcome).contains("ReferenceError"))
        #expect(stderr(outcome).contains("panel.js:2"))
    }

    @Test func consoleWritesToStderrBeforeTheFailure() throws {
        let ok = run("""
        function render() {
          console.log("hello", { a: 1 }, 2);
          console.error(new Error("careful"));
          return { panelAPI: 1, body: { kind: "empty", title: "x" } };
        }
        """)
        _ = try printed(ok)
        #expect(stderr(ok).hasPrefix("hello {\"a\":1} 2\nError: careful"))
        let failed = run("function render() { console.warn(\"first\"); throw new Error(\"then\"); }")
        #expect(stderr(failed).hasPrefix("first\n"))
    }

    // MARK: - Commands

    @Test func runAndRunAllAnswerInOrderAndOneCallRunsThemTogether() throws {
        let commands = FakeCommands([(["one"], .json("1")), (["two"], .failed("nope"))])
        let outcome = run("""
        function render() {
          const [a, b] = percolator.runAll([["gh", "one"], ["gh", "two"]]);
          const c = percolator.run(["gh", "one"], { stdin: "in" });
          const none = percolator.runAll([]);
          return { panelAPI: 1, body: { kind: "empty", title: [a.status, a.stdout, b.status, b.stderr.trim(), c.stdout, none.length].join(",") } };
        }
        """, commands: commands)
        #expect(try printed(outcome)["body"]?["title"] == .string("0,1,1,nope,1,0"))
        #expect(commands.requests == [
            ScriptCommand(arguments: ["gh", "one"]), ScriptCommand(arguments: ["gh", "two"]),
            ScriptCommand(arguments: ["gh", "one"], stdin: Data("in".utf8)),
        ])
    }

    @Test(arguments: [
        "percolator.run(\"gh issue list\")", "percolator.run([])", "percolator.run([\"gh\", 1])",
        "percolator.run([\"gh\"], { stdin: 3 })", "percolator.runAll(\"gh\")", "percolator.runAll([[\"gh\"], \"x\"])",
        "percolator.runAll([[\"gh\"], null])", "percolator.runAll([{ timeout: 3 }])", "percolator.run([\"gh\"], { timeout: 0 })",
        "percolator.run([\"gh\"], { timeout: \"3\" })", "percolator.run([\"gh\"], { timeout: NaN })",
    ])
    func aMalformedCommandThrowsWithoutRunningAnything(call: String) {
        let commands = FakeCommands()
        let outcome = run("function render() { \(call); return { panelAPI: 1, body: { kind: \"empty\", title: \"x\" } }; }", commands: commands)
        #expect(outcome.status == PanelScript.failureStatus)
        #expect(stderr(outcome).contains("TypeError"))
        #expect(commands.requests.isEmpty)
    }

    @Test func theHostAPICantBeReplacedOrReached() throws {
        let outcome = run("""
        function render() {
          const original = percolator.run;
          try { percolator.run = () => ({}); } catch (e) {}
          const replaced = percolator.run !== original;
          return { panelAPI: 1, body: { kind: "empty", title: [replaced, typeof __percolatorNative, typeof setTimeout].join(",") } };
        }
        """)
        #expect(try printed(outcome)["body"]?["title"] == .string("false,undefined,undefined"))
    }

    // MARK: - Cache

    @Test func theCacheKeepsPlainNamedFilesInItsFolder() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let cache = temp.url.appending(path: "cache", directoryHint: .isDirectory)
        let source = """
        function render() {
          const before = percolator.cache.read("state.json");
          const wrote = percolator.cache.write("state.json", "{\\"n\\":1}");
          const refused = ["../x", ".hidden", "a/b", "", "x".repeat(65)].map((n) => percolator.cache.write(n, "x"));
          return { panelAPI: 1, body: { kind: "empty", title: JSON.stringify([before, wrote, percolator.cache.read("state.json"), refused]) } };
        }
        """
        #expect(try printed(run(source, cache: cache))["body"]?["title"]
            == .string(#"[null,true,"{\"n\":1}",[false,false,false,false,false]]"#))
        #expect(try FileManager.default.contentsOfDirectory(atPath: cache.path) == ["state.json"])
        #expect(!FileManager.default.fileExists(atPath: temp.url.appending(path: "x").path))
        // No cache folder: reads are null, writes are dropped.
        #expect(try printed(run(source))["body"]?["title"] == .string("[null,false,null,[false,false,false,false,false]]"))
    }

    // MARK: - Program

    @Test func theProgramRunsAScriptInThePanelsFolderWithItsCache() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let panel = temp.url.appending(path: "panel", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: panel, withIntermediateDirectories: true)
        try Data(#"function render() { percolator.cache.write("seen", "1"); return { panelAPI: 1, body: { kind: "empty", title: "ok" } }; }"#.utf8)
            .write(to: panel.appending(path: "panel.js"))
        let cache = temp.url.appending(path: "cache", directoryHint: .isDirectory)
        let environment = ["PERCOLATOR_PANEL_DIR": panel.path, "PERCOLATOR_PANEL_CACHE": cache.path]
        let outcome = ScriptProgram.run(
            arguments: ["panel.js"], stdin: PrintedTree.input(), environment: environment, directory: temp.url, commands: FakeCommands())
        #expect(try printed(outcome)["body"]?["title"] == .string("ok"))
        #expect(FileManager.default.fileExists(atPath: cache.appending(path: "seen").path))
        // Without the panel's folder: the working directory.
        #expect(ScriptProgram.run(arguments: ["panel/panel.js"], stdin: Data(), environment: [:], directory: temp.url, commands: FakeCommands()).status == 0)
        #expect(ScriptProgram.run(
            arguments: ["./lib/../panel.js"], stdin: Data(), environment: environment, directory: temp.url, commands: FakeCommands()).status == 0)
    }

    @Test(arguments: ["/etc/panel.js", "../panel.js", "lib/../../panel.js", ".", "./"])
    func aScriptOutsideThePanelsFolderIsRefused(path: String) throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // The file exists outside the folder: a project panel's approval never covered it.
        try Data("function render() { return { panelAPI: 1, body: { kind: \"empty\", title: \"x\" } }; }".utf8)
            .write(to: temp.url.appending(path: "panel.js"))
        let panel = temp.url.appending(path: "panel", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: panel, withIntermediateDirectories: true)
        let outcome = ScriptProgram.run(
            arguments: [path], stdin: Data(), environment: ["PERCOLATOR_PANEL_DIR": panel.path], directory: temp.url, commands: FakeCommands())
        #expect(outcome.status == ScriptProgram.usageStatus)
        #expect(outcome.output.isEmpty)
        #expect(String(decoding: outcome.error, as: UTF8.self).contains("isn't inside the panel's folder"))
    }

    @Test(arguments: [[String](), [""], ["a.js", "extra"]])
    func aWrongCommandLineIsAUsageError(arguments: [String]) {
        let outcome = ScriptProgram.run(arguments: arguments, stdin: Data(), environment: [:], directory: URL(fileURLWithPath: "/"), commands: FakeCommands())
        #expect(outcome.status == ScriptProgram.usageStatus)
        #expect(outcome.output.isEmpty)
        #expect(String(decoding: outcome.error, as: UTF8.self).contains("usage"))
    }

    @Test func aMissingScriptSaysSo() {
        let outcome = ScriptProgram.run(
            arguments: ["nope.js"], stdin: Data(), environment: ["PERCOLATOR_PANEL_DIR": "/nonexistent"], directory: URL(fileURLWithPath: "/"),
            commands: FakeCommands())
        #expect(outcome.status == ScriptProgram.unreadableStatus)
        #expect(String(decoding: outcome.error, as: UTF8.self).contains("/nonexistent/nope.js"))
    }

    // MARK: - Processes

    @Test func realCommandsRunFromPathWithTheirInput() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let bin = temp.url.appending(path: "bin", directoryHint: .isDirectory)
        try FakeExecutable.install("#!/bin/sh\nprintf '%s|' \"$@\"\ncat\necho err >&2\nexit 3\n", at: bin.appending(path: "tool"))
        let commands = ProcessScriptCommands(environment: ["PATH": "\(bin.path):/bin:/usr/bin"])
        let results = commands.run([
            ScriptCommand(arguments: ["tool", "a b", "--", "c"], stdin: Data("input".utf8)),
            ScriptCommand(arguments: ["missing-tool"]),
            ScriptCommand(arguments: [bin.appending(path: "tool").path, "x"]),
        ])
        #expect(results[0] == ScriptCommandResult(status: 3, stdout: Data("a b|--|c|input".utf8), stderr: Data("err\n".utf8)))
        #expect(results[1].status == ProcessScriptCommands.notFoundStatus)
        #expect(results[2].stdout == Data("x|".utf8))
        #expect(commands.run([]).isEmpty)
        #expect(commands.run([ScriptCommand(arguments: [])]).first?.status == ProcessScriptCommands.notFoundStatus)
        #expect(commands.run([ScriptCommand(arguments: ["/nonexistent/tool"])]).first?.status == ProcessScriptCommands.notFoundStatus)
    }

    @Test func aCommandThatCantStartOrDiesOfASignalSaysSoLikeAShell() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        // Exists but isn't executable: 126, never "not found".
        let plain = temp.url.appending(path: "plain")
        try Data("#!/bin/sh\n".utf8).write(to: plain)
        let commands = ProcessScriptCommands(environment: ["PATH": "/bin:/usr/bin"])
        #expect(commands.run([ScriptCommand(arguments: [plain.path])]).first?.status == ProcessScriptCommands.cannotRunStatus)
        // Killed by SIGILL (4): 132, never gh's exit status 4.
        #expect(commands.run([ScriptCommand(arguments: ["/bin/sh", "-c", "kill -ILL $$"])]).first?.status == 128 + SIGILL)
    }

    @Test func aCommandsOptionsGoWithItInRunAllToo() throws {
        let commands = FakeCommands()
        _ = run("""
        function render() {
          percolator.runAll([["gh", "a"], { argv: ["gh", "b"], stdin: "in", timeout: 2.5 }]);
          percolator.run(["gh", "c"], { timeout: 3 });
          return { panelAPI: 1, body: { kind: "loading" } };
        }
        """, commands: commands)
        #expect(commands.requests == [
            ScriptCommand(arguments: ["gh", "a"]), ScriptCommand(arguments: ["gh", "b"], stdin: Data("in".utf8), timeout: 2.5),
            ScriptCommand(arguments: ["gh", "c"], timeout: 3),
        ])
    }

    /// #1656: a command past its time is killed; the others of the call finish as usual.
    @Test func aCommandPastItsTimeoutIsKilledAlone() {
        let commands = ProcessScriptCommands(environment: ["PATH": "/bin:/usr/bin"])
        let results = commands.run([
            ScriptCommand(arguments: ["/bin/sh", "-c", "echo started; exec sleep 600"], timeout: 0.5),
            ScriptCommand(arguments: ["/bin/sh", "-c", "exit 3"], timeout: 600),
        ])
        #expect(results.map(\.status) == [128 + SIGKILL, 3])
        #expect(results[1].stdout.isEmpty)
    }

    /// What a command started holds its outputs open past it: a time limit ends the call all the same, and what still belongs
    /// to the command goes with it. A command that left something behind on its own keeps its status.
    @Test(arguments: [("sleep 600 & echo $!; wait", 128 + SIGKILL, true), ("(sleep 600 & echo $!); exit 3", 3, false)])
    func aTimeoutEndsTheCallWhateverTheCommandStarted(script: String, status: Int32, killed: Bool) async throws {
        let commands = ProcessScriptCommands(environment: ["PATH": "/bin:/usr/bin"])
        let clock = ContinuousClock(), start = clock.now
        let result = try #require(commands.run([ScriptCommand(arguments: ["/bin/sh", "-c", script], timeout: 0.5)]).first)
        #expect(clock.now - start < TestTiming.prompt)
        #expect(result.status == status)
        let child = try #require(pid_t(String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        if killed {
            #expect(await waitFor { kill(child, 0) == -1 })
        } else {
            kill(child, SIGKILL)
        }
    }

    @Test func commandsJoinTheRunnersProcessGroupSoKillingItEndsThem() throws {
        let commands = ProcessScriptCommands(environment: ["PATH": "/bin:/usr/bin"])
        let result = try #require(commands.run([ScriptCommand(arguments: ["/bin/sh", "-c", "ps -o pgid= -p $$"])]).first)
        #expect(result.status == 0)
        #expect(String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == String(getpgrp()))
    }

    @Test func aCommandThatIgnoresItsInputNeitherHangsNorEndsTheRunner() {
        let commands = ProcessScriptCommands(environment: ["PATH": "/bin:/usr/bin"])
        // Far more than a pipe holds: the write fails once `true` exits, quietly.
        let results = commands.run([ScriptCommand(arguments: ["true"], stdin: Data(count: 4 * 1024 * 1024))])
        #expect(results.first?.status == 0)
        // Commands start with SIGPIPE as usual: `yes` ends when `head` closes the pipe.
        let piped = commands.run([ScriptCommand(arguments: ["/bin/sh", "-c", "yes | head -1"])])
        #expect(piped.first == ScriptCommandResult(status: 0, stdout: Data("y\n".utf8)))
    }
}
