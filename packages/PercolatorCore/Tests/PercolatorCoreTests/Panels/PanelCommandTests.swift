import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The daemon's typed panel verbs (#1424): each verb's fields read strictly, unknown verbs refused, and what a callback's
/// `then` may name.
@Suite(.timeLimit(.minutes(1))) struct PanelCommandTests {
    private func parse(_ verb: String, _ fields: [String: JSONValue] = [:]) throws -> PanelCommand {
        try PanelCommand.parse(PanelVerb(verb: verb, arguments: fields))
    }

    private func refusal(_ verb: String, _ fields: [String: JSONValue] = [:]) -> String? {
        do {
            _ = try parse(verb, fields)
            return nil
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
            return error.message
        } catch {
            Issue.record("unexpected \(error)")
            return nil
        }
    }

    static let host = HostID(rawValue: "h")

    @Test func everyVerbParses() throws {
        #expect(try parse("copy", ["text": .string("")]) == .copy(""))
        #expect(try parse("refresh") == .refresh)
        #expect(try parse("callback", ["id": .string("go"), "n": .number(1)]) == .callback(id: "go", arguments: ["n": .number(1)]))
        #expect(try parse("open.url", ["url": .string("HTTPS://x.dev/a")]) == .openURL("HTTPS://x.dev/a"))
        #expect(try parse("open.file", ["path": .string("a.swift")]) == .openFile(path: "a.swift", line: nil, column: nil))
        #expect(try parse("open.file", ["path": .string("a.swift"), "line": .number(3), "column": .number(4)])
            == .openFile(path: "a.swift", line: 3, column: 4))
        #expect(try parse("panel.open", ["panel": .string("prs"), "props": .object(["a": .null]), "region": .string("side")])
            == .panelOpen(panel: "prs", props: ["a": .null], region: .side))
        #expect(try parse("session.open", ["branch": .string("b")]) == .sessionOpen(session: nil, branch: "b"))
        #expect(try parse("session.open", ["session": .string("h:s")]) == .sessionOpen(session: SessionID(host: Self.host, local: "s"), branch: nil))
        let create = try parse("session.create", [
            "project": .string("h:p"), "name": .string("N"), "prompt": .string("P"), "worktree": .bool(true), "branch": .string("b"),
            "provider": .string("codex"), "autoName": .bool(true), "issue": .string("u"), "unknown": .number(1),
        ])
        #expect(create == .sessionCreate(PanelSessionCreate(
            remote: nil, project: ProjectID(host: Self.host, local: "p"), name: "N", prompt: "P", worktree: true, branch: "b",
            provider: "codex", autoName: true, issue: "u")))
        #expect(try parse("session.create") == .sessionCreate(PanelSessionCreate()))
    }

    @Test func badFieldsAndUnknownVerbsAreRefusedWithTheReason() {
        #expect(refusal("teleport", ["to": .string("mars")])?.contains("can't run the panel verb teleport") == true)
        #expect(refusal("copy")?.contains("text is missing") == true)
        #expect(refusal("callback") != nil)
        #expect(refusal("callback", ["id": .number(1)]) != nil)
        for url in ["ftp://x", "file:///etc/passwd", "javascript:alert(1)", "x", "mailto:a@b.c"] {
            #expect(refusal("open.url", ["url": .string(url)]) != nil, "\(url)")
        }
        #expect(refusal("open.file", ["path": .string("a"), "line": .number(0)]) != nil)
        #expect(refusal("open.file", ["path": .string("a"), "line": .number(1.5)]) != nil)
        #expect(refusal("open.file", ["path": .string("a"), "column": .number(2)]) != nil)
        #expect(refusal("open.file", ["path": .string("")]) != nil)
        #expect(refusal("panel.open", ["panel": .string("p"), "region": .string("left")]) != nil)
        #expect(refusal("panel.open", ["panel": .string("p"), "props": .array([])]) != nil)
        let huge = JSONValue.string(String(repeating: "x", count: PanelTab.maxJSONBytes))
        #expect(refusal("panel.open", ["panel": .string("p"), "props": .object(["x": huge])]) != nil)
        #expect(refusal("session.open") != nil)
        #expect(refusal("session.open", ["session": .string("h:s"), "branch": .string("b")]) != nil)
        #expect(refusal("session.open", ["session": .string("nocolon")]) != nil)
        #expect(refusal("session.create", ["remote": .string("r"), "project": .string("h:p")]) != nil)
        #expect(refusal("session.create", ["project": .string("bad")]) != nil)
        #expect(refusal("session.create", ["worktree": .string("yes")]) != nil)
        #expect(refusal("session.create", ["worktree": .bool(false), "branch": .string("b")])?.contains("branch needs a worktree") == true)
        #expect(refusal("session.create", ["settings": .object([:]), "prompt": .number(1)]) != nil)
    }

    @Test func terminalAgentAndComposerVerbsParse() throws {
        #expect(try parse("terminal.run", ["command": .string("make test")])
            == .terminalRun(PanelTerminalRun(command: "make test", terminal: nil, cwd: nil, closeOnSuccess: false)))
        #expect(try parse("terminal.run", [
            "command": .string("make"), "terminal": .string("Build"), "cwd": .string("apps"), "close": .string("onSuccess"),
        ]) == .terminalRun(PanelTerminalRun(command: "make", terminal: "Build", cwd: "apps", closeOnSuccess: true)))
        #expect(try parse("terminal.run", ["command": .string("x"), "close": .string("never")])
            == .terminalRun(PanelTerminalRun(command: "x", terminal: nil, cwd: nil, closeOnSuccess: false)))
        #expect(try parse("agent.prompt", ["text": .string("Review #12")]) == .agentPrompt("Review #12"))
        #expect(try parse("composer.insert", ["text": .string("See #12 ")]) == .composerInsert(.text("See #12 ")))
        #expect(try parse("composer.insert", ["path": .string("Sources/a.swift")]) == .composerInsert(.path("Sources/a.swift")))
    }

    @Test func terminalAgentAndComposerVerbsRefuseBadFields() {
        #expect(refusal("terminal.run")?.contains("command is missing") == true)
        #expect(refusal("terminal.run", ["command": .string("")]) != nil)
        #expect(refusal("terminal.run", ["command": .string("x"), "close": .string("always")])?.contains("close") == true)
        #expect(refusal("terminal.run", ["command": .string("x"), "cwd": .number(1)]) != nil)
        #expect(refusal("terminal.run", ["command": .string("x"), "terminal": .bool(true)]) != nil)
        let long = String(repeating: "x", count: PanelTerminalRun.maxCommandBytes + 1)
        #expect(refusal("terminal.run", ["command": .string(long)])?.contains("command") == true)
        #expect(refusal("terminal.run", ["command": .string("x"), "terminal": .string(String(repeating: "n", count: 200))]) != nil)
        #expect(refusal("agent.prompt")?.contains("text is missing") == true)
        #expect(refusal("agent.prompt", ["text": .string("")]) != nil)
        #expect(refusal("composer.insert")?.contains("one of text or path") == true)
        #expect(refusal("composer.insert", ["text": .string("a"), "path": .string("b")])?.contains("one of text or path") == true)
        #expect(refusal("composer.insert", ["path": .number(1)]) != nil)
    }

    @Test func aThenMayNameAnyVerbButACallbackOrRefresh() throws {
        #expect(try parse("terminal.run", ["command": .string("x")]).isChainable)
        #expect(try parse("agent.prompt", ["text": .string("x")]).isChainable)
        #expect(try parse("composer.insert", ["text": .string("x")]).isChainable)
        #expect(try !parse("callback", ["id": .string("x")]).isChainable)
        #expect(try !parse("refresh").isChainable)
        #expect(try parse("copy", ["text": .string("x")]).isChainable)
        #expect(try parse("settings.open") == .settingsOpen && parse("settings.open").isChainable)
        #expect(try parse("session.open", ["branch": .string("b")]).isChainable)
    }

    @Test func aCreatesParamsNameItAndPickItsWorkspace() {
        let project = ProjectID(host: Self.host, local: "p")
        let branch = PanelSessionCreate(worktree: true, branch: "fix").params(in: project)
        #expect(branch.name == "fix" && branch.workspace == .newWorktree(branch: "fix", baseRef: nil) && branch.autoName == nil)
        let prompted = PanelSessionCreate(prompt: "Fix the crash\nin detail", worktree: false).params(in: project)
        #expect(prompted.name.isEmpty && prompted.workspace == .root && prompted.autoName == nil && prompted.prompt != nil)
        let unnamed = PanelSessionCreate(prompt: "Fix the crash\nin detail", autoName: false).params(in: project)
        #expect(unnamed.name == "Fix the crash" && unnamed.autoName == false)
        #expect(PanelSessionCreate(prompt: "x", branch: "b").params(in: project).name == "b")
        #expect(PanelSessionCreate(prompt: "x", branch: "b", autoName: true).params(in: project).name.isEmpty)
        #expect(PanelSessionCreate(prompt: " \n").params(in: project).name == "Panel session")
        let named = PanelSessionCreate(name: "Mine", prompt: "x", worktree: true, autoName: false).params(in: project)
        #expect(named.name == "Mine" && named.autoName == false && named.workspace == .newWorktree(branch: nil, baseRef: nil))
        #expect(PanelSessionCreate(worktree: true).params(in: project).name == "Panel session")
        // Neither worktree nor branch: the project's default workspace (a plain folder's root, a git project's setting).
        #expect(PanelSessionCreate(prompt: "x").params(in: project).workspace == nil)
        #expect(PanelSessionCreate(branch: "b").params(in: project).workspace == .newWorktree(branch: "b", baseRef: nil))
    }
}
