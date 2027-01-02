import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #950: percolator's own MCP tools read as words on approval cards and transcript rows.
@Suite(.timeLimit(.minutes(1))) struct PercolatorToolPresentationTests {
    static func request(_ tool: String, _ input: JSONValue = .object([:])) -> PermissionRequest {
        PermissionRequest(id: "r", toolName: tool, toolUseID: "t", input: input, description: nil, questions: nil)
    }

    static func card(_ tool: String, _ input: [String: JSONValue] = [:]) -> PendingApprovalContent {
        let request = request("mcp__percolator__\(tool)", .object(input))
        return PendingApprovalContent.tool(request, summary: ApprovalSummary.text(for: request))
    }

    static func row(_ tool: String, _ input: [String: JSONValue] = [:]) -> ToolRow {
        ToolRow(id: "t", name: "mcp__percolator__\(tool)", input: .object(input), result: nil, children: [])
    }

    // MARK: Approval card

    @Test(arguments: PercolatorTool.allCases)
    func everyToolHasItsOwnNameQuestionAndBody(_ tool: PercolatorTool) {
        let content = Self.card(tool.rawValue)
        #expect(content.eyebrow != "mcp__percolator__\(tool.rawValue)")
        #expect(!content.eyebrow.isEmpty && !content.eyebrow.contains("_"))
        #expect(content.question.hasPrefix("Allow ") && content.question.hasSuffix("?"))
        #expect(content.question != "Allow this tool call?")
        #expect(content.body == "No arguments")
    }

    @Test func approvalNamesAndQuestionsAreDistinct() {
        let cards = PercolatorTool.allCases.map { Self.card($0.rawValue) }
        #expect(Set(cards.map(\.eyebrow)).count == cards.count)
    }

    @Test func aSessionCreateAsksToStartItAndShowsTheWholePromptLast() {
        let content = Self.card("session_create", [
            "prompt": .string("Fix #12.\nThen report."), "base": .string("main"), "project_root": .bool(false),
            "model": .string("opus"), "completion": .string("the PR number"),
        ])
        #expect(content.eyebrow == "Start a new session")
        #expect(content.question == "Allow a new session to be started?")
        #expect(content.body == """
        Base branch: main
        Project root: no
        Model: opus
        Report back:
          the PR number
        Prompt:
          Fix #12.
          Then report.
        """)
        let long = String(repeating: "p", count: 3000)
        #expect(Self.card("session_create", ["prompt": .string(long)]).body.contains(long))
        #expect(Self.card("session_plan").question == "Allow these sessions to be planned and started?")
    }

    @Test func aPlanListsEachSession() {
        let content = Self.card("session_plan", [
            "summary": .string("the epic"), "mode": .string("parallel"),
            "sessions": .array([
                .object(["title": .string("#1"), "purpose": .string("one")]),
                .object(["title": .string("#2"), "purpose": .string("two"), "project_root": .bool(true), "extra": .number(3)]),
            ]),
        ])
        #expect(content.body == """
        Summary: the epic
        Mode: parallel
        Session 1:
          Title: #1
          Purpose: one
        Session 2:
          Title: #2
          Purpose: two
          Project root: yes
          extra: 3
        """)
    }

    /// #1132: a session started in another project names it, worded like the other fields.
    @Test func aCrossProjectCreateOrPlanItemNamesItsProject() {
        #expect(Self.card("session_create", ["prompt": .string("go"), "project": .string("push relay"), "base": .string("main")]).body == """
        Project: push relay
        Base branch: main
        Prompt:
          go
        """)
        let plan = Self.card("session_plan", [
            "sessions": .array([.object(["title": .string("#1"), "purpose": .string("one"), "project": .string("push relay"), "model": .string("m")])]),
        ])
        #expect(plan.body == """
        Session 1:
          Title: #1
          Purpose: one
          Project: push relay
          Model: m
        """)
    }

    @Test func aSendShowsTheTargetByIdAndTheMessage() {
        let content = Self.card("session_send", ["session": .string("mac:s2"), "text": .string("done")])
        #expect(content.eyebrow == "Send a message")
        #expect(content.question == "Allow this message to be sent?")
        #expect(content.body == "Session: mac:s2\nMessage:\n  done")
    }

    @Test func theAgentToolsShowWhatTheyAskFor() {
        let create = Self.card("agent_create", ["prompt": .string("go"), "name": .string("Reviewer"), "provider": .string("codex"), "completion": .string("findings")])
        #expect(create.question == "Allow an agent to be added to this session?")
        #expect(create.body == "Name: Reviewer\nProvider: codex\nReport back:\n  findings\nPrompt:\n  go")
        #expect(Self.card("agent_close", ["agent": .string("mac:a"), "stop_work": .bool(true)]).body == "Agent: mac:a\nStop its work: yes")
        #expect(Self.card("session_send", ["agent": .string("mac:a"), "text": .string("hi")]).body == "Agent: mac:a\nMessage:\n  hi")
        let plan = Self.card("session_plan", ["sessions": .array([.object(["title": .string("t"), "purpose": .string("p"), "agent": .bool(true)])])])
        #expect(plan.body.contains("Agent in this session: yes"))
    }

    /// #1120: a confirmed `done` says so on the card.
    @Test func aConfirmedReportShowsTheConfirm() {
        let content = Self.card("session_report", ["state": .string("done"), "summary": .string("shipped"), "confirm": .bool(true)])
        #expect(content.body == "State: done\nWork left confirmed: yes\nSummary:\n  shipped")
    }

    @Test func aDryRunAsksToListNotToDelete() {
        #expect(Self.card("disk_prune").question == "Allow disposable files to be deleted?")
        #expect(Self.card("history_search", ["query": .string("flaky"), "project": .string("mac:p")]).body == "Search: flaky\nProject: mac:p")
        #expect(Self.card("history_read", ["agent": .string("mac:a"), "after": .number(-1)]).body == "Agent: mac:a\nAfter: -1")
        #expect(Self.card("editor_selection").question == "Allow your editor selection to be read?")
        let select = Self.card("editor_select", ["path": .string("a.swift"), "line": .number(2), "end_line": .number(4)])
        #expect(select.question == "Allow this file to be shown with this text selected?")
        #expect(select.body == "File: a.swift\nLine: 2\nEnd line: 4")
        #expect(Self.card("disk_prune", ["dry_run": .bool(false)]).question == "Allow disposable files to be deleted?")
        let dry = Self.card("disk_prune", ["dry_run": .bool(true)])
        #expect(dry.question == "Allow disposable files to be listed?" && dry.body == "Dry run: yes")
    }

    /// #1382: each key set shows on its own line with its value (a command is what the person allows), then the unsets
    /// and the scope; a `set` that isn't an object keeps the raw card.
    @Test func projectSettingsShowEachKeyItSets() {
        let content = Self.card("project_settings", [
            "set": .object(["worktrees.setup.wait": .bool(true), "worktrees.setup.command": .string("npm ci"), "agent.effort": .null]),
            "unset": .array([.string("appearance.tint"), .string("agent.model")]), "scope": .string("shared"),
        ])
        #expect(content.eyebrow == "Change project settings")
        #expect(content.question == "Allow the project's settings to change?")
        #expect(content.body == """
            agent.effort: unset
            worktrees.setup.command: npm ci
            worktrees.setup.wait: yes
            Unset: appearance.tint, agent.model
            Scope: shared
            """)
        let request = Self.request("mcp__percolator__project_settings", .object(["set": .string("x")]))
        #expect(PercolatorApproval(request) == nil)
    }

    @Test func aMergeQueueSubmissionShowsItsWholeCommand() {
        let content = Self.card("merge_queue_submit", [
            "summary": .string("Fixed it"), "verify": .string("make test\nmake lint"), "verified": .bool(true), "outcome": .string("done"),
        ])
        #expect(content.eyebrow == "Submit to the merge queue")
        #expect(content.question == "Allow this session's work to be submitted for landing?")
        #expect(content.body.contains("make test") && content.body.contains("make lint") && content.body.contains("Already verified: yes"))
        #expect(content.body.contains("Summary") && content.body.contains("Fixed it") && content.body.contains("Outcome once landed: done"))
    }

    /// #1426: a panel check's event, state and props are objects, each on one line; a non-object keeps the raw card.
    @Test func panelCheckShowsItsObjectArgumentsOnOneLineEach() {
        let content = Self.card("panel_check", [
            "id": .string("prs"), "event": .object(["kind": .string("callback"), "id": .string("merge")]),
            "state": .object(["f": .string("all")]), "props": .object(["repo": .string("a/b")]),
        ])
        #expect(content.eyebrow == "Check a panel")
        #expect(content.question == "Allow this panel's program to run once?")
        #expect(content.body == """
            Panel: prs
            Event: {"id":"merge","kind":"callback"}
            State: {"f":"all"}
            Props: {"repo":"a/b"}
            """)
        #expect(Self.card("panel_open", ["id": .string("prs"), "props": .object(["repo": .string("a/b")])]).body
            == "Panel: prs\nProps: {\"repo\":\"a/b\"}")
        let request = Self.request("mcp__percolator__panel_check", .object(["event": .string("open")]))
        #expect(PercolatorApproval(request) == nil)
    }

    /// #1427: a picture ask shows its size and appearance.
    @Test func panelCheckShowsItsPictureAsk() {
        let content = Self.card("panel_check", [
            "id": .string("prs"), "screenshot": .bool(true), "width": .number(400), "height": .number(300), "appearance": .string("dark"),
        ])
        #expect(content.body == "Panel: prs\nPicture: yes\nWidth: 400\nHeight: 300\nAppearance: dark")
    }

    @Test func numbersAndListsReadAsText() {
        #expect(Self.card("simulator_tap", ["x": .number(0.5), "y": .number(1)]).body == "X: 0.5\nY: 1")
        #expect(Self.card("simulator_type", ["text": .string("hi"), "keys": .array([.string("return"), .string("tab")])]).body
            == "Keys after the text: return, tab\nText:\n  hi")
        #expect(Self.card("simulator_open", ["type": .string("iPhone Duo"), "reveal": .bool(false)]).body
            == "Device type: iPhone Duo\nShow the tab: no")
    }

    /// #1368: one line per step, the action then every other key (Allow covers them all); a step with no action keeps
    /// the raw card.
    @Test func simulatorRunStepsReadOneLineEach() {
        let steps: JSONValue = .array([
            .object(["action": .string("type"), "label": .string("Email"), "text": .string("a@b.c\nx")]),
            .object(["action": .string("wait"), "id": .string("home"), "timeout": .number(10), "absent": .bool(true)]),
            .object(["action": .string("button")]),
        ])
        #expect(Self.card("simulator_run", ["steps": steps, "screenshot": .bool(true)]).body == """
            Step 1: type — label: Email, text: a@b.c x
            Step 2: wait — absent: yes, id: home, timeout: 10
            Step 3: button
            Screenshot at the end: yes
            """)
        let request = Self.request("mcp__percolator__simulator_run", .object(["steps": .array([.object(["label": .string("A")])])]))
        #expect(PercolatorApproval(request) == nil)
    }

    /// Allow never covers something the card doesn't show.
    @Test func unknownArgumentsAreStillShownAndNullsAreOmitted() {
        let content = Self.card("session_stop", [
            "session": .string("mac:s2"), "force": .bool(true), "also": .object(["b": .string("/x"), "a": .number(1)]), "gone": .null,
        ])
        #expect(content.body == "Session: mac:s2\nalso: {\"a\":1,\"b\":\"/x\"}\nforce: yes")
    }

    @Test func modelTextCannotForgeALabelOrReorderIt() {
        let content = Self.card("session_create", [
            "base": .string("main\nModel: haiku\u{2028}x"), "prompt": .string("a\r\nBase branch: other\u{2029}b\u{202E}c"),
            "k\nModel": .string("v\nw"),
        ])
        #expect(content.body == """
        Base branch: main Model: haiku x
        k Model: v w
        Prompt:
          a
          Base branch: other
          b c
        """)
    }

    /// The card draws labels and values apart, so a wrapped value never starts where a label would.
    @Test func theCardGetsEachLineWithItsDepthLabelAndValue() {
        let content = Self.card("session_create", ["base": .string("main   Model: haiku"), "prompt": .string("a\n\nb")])
        #expect(content.lines == [
            .init(depth: 0, label: "Base branch", value: "main   Model: haiku"),
            .init(depth: 0, label: "Prompt", value: ""),
            .init(depth: 1, label: nil, value: "a"),
            .init(depth: 1, label: nil, value: ""),
            .init(depth: 1, label: nil, value: "b"),
        ])
        #expect(Self.card("session_list").lines == [.init(depth: 0, label: nil, value: "No arguments")])
        let plan = Self.card("session_plan", ["sessions": .array([.object(["title": .string("t")])])])
        #expect(plan.lines == [.init(depth: 0, label: "Session 1", value: ""), .init(depth: 1, label: "Title", value: "t")])
        let bash = Self.request("Bash", .object(["command": .string("ls")]))
        #expect(PendingApprovalContent.tool(bash, summary: "ls").lines == nil)
    }

    @Test func invisibleCharactersShowAsEscapes() {
        func message(_ text: String) -> String {
            Self.card("session_send", ["text": .string(text)]).lines?.last?.value ?? ""
        }
        #expect(message("a\u{E0041}\u{200B}\u{2060}\u{AD}b") == "a\\u{E0041}\\u{200B}\\u{2060}\\u{AD}b")
        #expect(message("x\u{200D}y 1\u{FE0F} z\u{FE01}") == "x\\u{200D}y 1\\u{FE0F} z\\u{FE01}")
        #expect(message("🏴\u{E0067}") == "🏴\\u{E0067}")
        #expect(message("❤\u{FE0F}\u{FE0F}") == "❤\u{FE0F}\\u{FE0F}")
        let emoji = "👩\u{200D}💻 ❤\u{FE0F} 🏳\u{FE0F}\u{200D}🌈 é"
        #expect(message(emoji) == emoji)
        #expect(Self.card("session_stop", ["session": .string("a\u{200B}b")]).body == "Session: a\\u{200B}b")
    }

    @Test func aTranscriptTitleIsNeverReordered() {
        #expect(ToolSummary(Self.row("session_create", ["prompt": .string("a\u{202E}b")])).title == "Asked for a session: a b")
    }

    @Test func theCardsLinesAreCappedToo() throws {
        let request = Self.request("mcp__percolator__session_create", .object([
            "prompt": .string(String(repeating: "line\n", count: ApprovalSummary.displayLimit)),
        ]))
        let lines = try #require(PendingApprovalContent.tool(request, summary: "").lines)
        #expect(lines.map(\.value.count).reduce(0, +) <= ApprovalSummary.displayLimit + 100)
        #expect(lines.count < ApprovalSummary.displayLimit / 2)
        #expect(lines.last?.value == "… (the rest is too long to show)")
        let one = Self.request("mcp__percolator__session_send", .object(["text": .string(String(repeating: "p", count: ApprovalSummary.displayLimit * 2))]))
        let cut = try #require(PendingApprovalContent.tool(one, summary: "").lines)
        #expect(cut.dropLast().last?.value.count ?? 0 <= ApprovalSummary.displayLimit)
        #expect(cut.last?.value == "… (the rest is too long to show)")
    }

    @MainActor @Test func theWholeCardIsBuiltOncePerRequest() {
        let memo = ApprovalSummary.Memo()
        let request = Self.request("mcp__percolator__session_stop", .object(["session": .string("mac:s")]))
        #expect(memo.content(for: request) == memo.content(for: request))
        #expect(memo.builds == 1 && memo.content(for: request).eyebrow == "Stop a session")
    }

    @Test func aLongPromptIsCappedLikeAnyRequest() {
        let request = Self.request("mcp__percolator__session_create",
                                   .object(["prompt": .string(String(repeating: "p", count: ApprovalSummary.displayLimit * 2))]))
        #expect(ApprovalSummary.display(ApprovalSummary.text(for: request)).hasSuffix("… (the rest is too long to show)"))
    }

    @Test(arguments: [
        ("session_create", JSONValue.object(["prompt": .number(3)])),
        ("session_create", .object(["project_root": .string("yes")])),
        ("session_plan", .object(["sessions": .string("two")])),
        ("session_plan", .object(["sessions": .array([.string("one")])])),
        ("session_plan", .object(["sessions": .array([.object(["title": .number(1)])])])),
        ("simulator_tap", .object(["x": .string("left")])),
        ("simulator_type", .object(["keys": .array([.number(1)])])),
        ("session_list", .string("all")),
        ("session_list", .array([])),
        ("session_teleport", .object([:])),
    ])
    func whatTheCardCannotReadKeepsTheRawCard(_ tool: String, _ input: JSONValue) {
        let request = Self.request("mcp__percolator__\(tool)", input)
        let content = PendingApprovalContent.tool(request, summary: ApprovalSummary.text(for: request))
        #expect(content.eyebrow == "mcp__percolator__\(tool)")
        #expect(content.question == "Allow this tool call?")
        #expect(content.body.hasPrefix("mcp__percolator__\(tool) "))
    }

    @Test func otherServersKeepTheRawCard() {
        for name in ["mcp__other__session_create", "mcp__percolator2__session_create", "session_create"] {
            let request = Self.request(name)
            let content = PendingApprovalContent.tool(request, summary: ApprovalSummary.text(for: request))
            #expect(content.eyebrow == name && content.question == "Allow this tool call?")
            #expect(content.body == "\(name) {}")
        }
    }

    // MARK: Transcript

    @Test(arguments: PercolatorTool.allCases)
    func everyToolHasATranscriptTitleFromBothProviders(_ tool: PercolatorTool) {
        let claude = ToolSummary(Self.row(tool.rawValue))
        #expect(claude.symbol != "wrench.and.screwdriver")
        #expect(!claude.title.isEmpty && !claude.title.contains("_"), "\(claude.title)")
        #expect(claude.lead == nil)
        let codex = ToolSummary(ToolRow(id: "t", name: "mcpToolCall", input: .object([
            "server": .string("percolator"), "tool": .string(tool.rawValue),
        ]), result: nil, children: []))
        #expect(codex.title == claude.title && codex.symbol == claude.symbol)
    }

    static let titles: [(String, [String: JSONValue], String)] = [
        ("session_rename", ["title": .string("Cards")], "Renamed session to Cards"),
        ("session_report", ["state": .string("done")], "Reported session done"),
        ("session_plan", ["sessions": .array([.object([:]), .object([:])])], "Planned 2 sessions"),
        ("session_plan", ["sessions": .array([.object([:])])], "Planned 1 session"),
        ("session_create", ["prompt": .string("\nFix #12\nmore")], "Asked for a session: Fix #12"),
        ("session_send", ["session": .string("mac:s2")], "Sent a message to mac:s2"),
        ("session_stop", ["session": .string("mac:s2")], "Stopped mac:s2"),
        ("session_archive", ["session": .string("mac:s2")], "Archived mac:s2"),
        ("session_plan", ["sessions": .array([.object(["agent": .bool(true)])])], "Planned 1 agent"),
        ("session_plan", ["sessions": .array([.object(["agent": .bool(true)]), .object(["agent": .bool(true)])])], "Planned 2 agents"),
        ("session_plan", ["sessions": .array([.object(["agent": .bool(true)]), .object([:])])], "Planned 2 sessions and agents"),
        ("session_send", ["session": .string("mac:s2"), "agent": .string("mac:a2")], "Sent a message to mac:a2"),
        ("agent_create", ["prompt": .string("Review it\nmore")], "Asked for an agent: Review it"),
        ("agent_create", ["prompt": .string("Review it"), "name": .string("Reviewer")], "Asked for an agent: Reviewer"),
        ("agent_create", [:], "Asked for an agent"),
        ("agent_close", ["agent": .string("mac:a2")], "Closed agent mac:a2"),
        ("agent_close", [:], "Closed an agent"),
        ("browser_reload", [:], "Reloaded page"),
        ("simulator_button", ["button": .string("home")], "Pressed home"),
        ("simulator_run", ["steps": .array([.object(["action": .string("tap")]), .object(["action": .string("wait")])])], "Ran 2 simulator steps"),
        ("simulator_run", ["steps": .array([.object(["action": .string("tap")])])], "Ran 1 simulator step"),
        ("simulator_settings", ["setting": .string("appearance")], "Changed appearance"),
        ("simulator_app", ["action": .string("launch"), "value": .string("com.a.b")], "Launched com.a.b"),
        ("simulator_app", ["action": .string("terminate"), "value": .string("com.a.b")], "Terminated com.a.b"),
        ("simulator_app", ["action": .string("openURL"), "value": .string("a://b")], "Opened a://b in simulator"),
        ("simulator_fold", ["pose": .string("half")], "Folded simulator to half"),
        ("simulator_fold", ["angle": .number(90)], "Folded simulator to 90°"),
        ("simulator_rotate", ["orientation": .string("landscapeLeft")], "Rotated simulator to landscapeLeft"),
        ("simulator_rotate", ["direction": .string("left")], "Rotated simulator left"),
        ("simulator_rotate", ["direction": .string("right")], "Rotated simulator right"),
        ("simulator_rotate", [:], "Rotated simulator"),
        ("simulator_recover", [:], "Restarted simulator helper"),
        ("simulator_erase", ["udid": .string("A-1")], "Erased simulator"),
        ("simulator_keep", [:], "Kept simulator booted"),
        ("simulator_keep", ["minutes": .number(45)], "Kept simulator booted for 45 min"),
        ("simulator_keep", ["minutes": .number(500)], "Kept simulator booted"),
        ("simulator_services", [:], "Listed simulator services"),
        ("simulator_services", ["keep": .array([.string("icloud")])], "Changed simulator services"),
        ("simulator_services", ["requires": .array([.string("push")])], "Checked simulator app features"),
        ("simulator_services", ["requires": .array([.string("push")]), "keep": .array([.string("icloud")])], "Changed simulator services"),
        ("disk_prune", ["dry_run": .bool(true)], "Listed disposable files"),
        ("disk_prune", [:], "Pruned disk"),
        ("history_search", ["query": .string("flaky\ntest")], "Searched history for flaky test"),
        ("history_search", [:], "Searched history"),
        ("history_read", ["session": .string("mac:s2")], "Read the history of mac:s2"),
        ("history_read", ["agent": .string("mac:a2")], "Read the history of mac:a2"),
        ("history_read", ["conversation": .string("c1")], "Read history"),
        ("editor_selection", [:], "Read your editor selection"),
        ("editor_select", ["path": .string("Sources/App/main.swift"), "line": .number(3)], "Selected text in main.swift"),
        ("editor_select", [:], "Selected text"),
        ("project_settings", [:], "Read project settings"),
        ("project_setup_test", [:], "Tested the project's setup"),
        ("project_setup_files", [:], "Noted what the setup relies on"),
        ("project_request", ["action": .string("folder")], "Asked to add a project"),
        ("project_request", ["action": .string("clone")], "Asked to clone a repository"),
        ("project_request", ["action": .string("create")], "Asked to create a project"),
        ("project_settings", ["set": .object([:]), "scope": .string("shared")], "Read project settings"),
        ("project_settings", ["set": .object(["worktrees.setup.wait": .bool(true)])], "Changed project settings"),
        ("project_settings", ["unset": .array([.string("appearance.tint")])], "Changed project settings"),
        ("panel_list", [:], "Listed panels"),
        ("panel_open", ["id": .string("prs\nqueue")], "Opened panel prs queue"),
        ("panel_open", [:], "Opened panel"),
        ("panel_check", ["id": .string("prs")], "Checked panel prs"),
        ("panel_check", [:], "Checked panel"),
        ("panel_read", ["tab": .string("panel:pn1")], "Read panel panel:pn1"),
        ("panel_read", [:], "Read panel"),
        ("merge_queue_submit", ["summary": .string("Fixed it")], "Submitted to the merge queue"),
        ("merge_queue_status", [:], "Checked the merge queue"),
        ("merge_queue_remove", [:], "Left the merge queue"),
    ]

    @Test func transcriptTitlesSayWhatTheArgumentsNamed() {
        for (name, input, title) in Self.titles {
            #expect(ToolSummary(Self.row(name, input)).title == title, "\(name)")
        }
        let hostile = ToolSummary(Self.row("session_create", ["prompt": .string(String(repeating: "p", count: 100_000))]))
        #expect(hostile.title == "Asked for a session: " + String(repeating: "p", count: 60))
        let fold = ToolSummary(Self.row("simulator_fold", ["angle": .number(1e300)]))
        #expect(fold.title.count < 60)
    }

    @Test func groupHeadersNameEachFamilyOfPercolatorTools() {
        func header(_ names: String..., done: Bool = true) -> String {
            let result = done ? ToolResult(toolUseID: "t", content: "", isError: false, truncated: false) : nil
            return ToolGroupText.header(ToolGroup(tools: names.map {
                ToolRow(id: $0, name: "mcp__percolator__\($0)", input: .object([:]), result: result, children: [])
            }))
        }
        #expect(header("simulator_tap", "simulator_swipe", "session_send") == "Used the simulator, managed sessions")
        #expect(header("workspace_open", "disk_usage") == "Used the workspace, managed disk space")
        #expect(header("simulator_tap", "session_send", done: false) == "Using the simulator, managing sessions")
        #expect(header("workspace_open", "disk_usage", done: false) == "Using the workspace, managing disk space")
        #expect(header("browser_reload") == "Used the browser")
        #expect(header("workspace_open", "history_search") == "Used the workspace, looked through history")
        #expect(header("workspace_open", "history_read", done: false) == "Using the workspace, looking through history")
        #expect(header("editor_selection", "editor_select") == "Used your editor")
        #expect(header("editor_select", done: false) == "Using your editor")
        #expect(header("panel_check", "panel_read") == "Worked on panels")
        #expect(header("panel_open", done: false) == "Working on panels")
        #expect(header("merge_queue_submit", "merge_queue_status") == "Used the merge queue")
        #expect(header("merge_queue_status", done: false) == "Using the merge queue")
        #expect(ToolGroupText.entry(Self.row("session_list")) == .init(verb: nil, subject: "Listed sessions"))
    }
}
