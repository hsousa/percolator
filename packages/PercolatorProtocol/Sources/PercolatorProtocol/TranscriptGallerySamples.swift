import Foundation

/// The transcript gallery's sessions (#1439): agent events that between them draw every transcript row. Not wire: one
/// source for the daemon's demo home (Core `DemoTranscriptSeed`, `scripts/demo-sidebar.sh`) and the UI's row gallery
/// (PercolatorUI `TranscriptGallery`, its coverage test). "every settled row" holds what stays in a transcript; each live
/// state ends a transcript, so each has its own session. A new `TranscriptRow` kind or state needs its events here.
public enum TranscriptGallerySamples {
    public struct Sample: Sendable {
        public var name: String
        public var status: SessionStatus = .idle
        public var pending: PendingRequestSummary.Kind?
        public var lastExit: AgentExit?
        public var events: [AgentEvent]
    }

    /// The pending request's id in the waiting samples.
    public static let requestID = "gallery-request"

    public static func samples(now: Date) -> [Sample] {
        [
            Sample(name: "every settled row", events: settled(now: now)),
            Sample(name: "live: percolating", status: .running, events: [prompt("p", "Take a look at the failing build.", now)]),
            Sample(name: "live: thinking", status: .running, events: [
                prompt("p", "Why is launch slow?", now), think("t1", "Launch reads every project's settings"),
            ]),
            // A thought without text has no row: the activity row is the turn's only line.
            Sample(name: "live: thinking, hidden", status: .running, events: [
                prompt("p", "Why is launch slow?", now), think("t1", ""),
            ]),
            Sample(name: "live: writing", status: .running, events: [
                prompt("p", "Summarise the change.", now), say("m1", "The rows now share one style source, so"),
            ]),
            Sample(name: "live: running tools", status: .running, events: [
                prompt("p", "Run the tests.", now),
                use("m1", bash("a", "ls", "List the project files")), result("a", "Package.swift\nSources\nTests"),
                use("m2", bash("b", "swift test", "Run the whole test suite")),
                .toolActivity(ToolActivity(toolUseID: "b", elapsedSeconds: 42)),
            ]),
            Sample(name: "live: generating an image", status: .running, events: [
                prompt("p", "Draw an icon for the gallery.", now),
                use("m1", ToolUse(id: "a", name: "imageGeneration", input: .object([:]))),
            ]),
            Sample(name: "done: generated images", events: [
                prompt("p1", "Draw an icon for the gallery.", now),
                use("m1", ToolUse(id: "a", name: "imageGeneration", input: .object([:]))), picture("a", pictures[0], "A round icon"),
                say("m2", "Here is a round one."),
                .turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 42_000, costUSD: nil)),
                prompt("p2", "Show me a few more shapes.", now),
                use("m3", ToolUse(id: "b", name: "imageGeneration", input: .object([:]))), picture("b", pictures[0], "A circle"),
                use("m4", ToolUse(id: "c", name: "imageGeneration", input: .object([:]))), picture("c", pictures[1], "A diamond"),
                use("m5", ToolUse(id: "d", name: "imageGeneration", input: .object([:]))), picture("d", pictures[2], "A tall block"),
                say("m6", "Three shapes: a circle, a diamond and a tall block."),
                .turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 150_000, costUSD: nil)),
            ]),
            // A background task's notification woke the agent after it answered: a turn with no prompt of its own.
            Sample(name: "done: followed up", events: [
                prompt("p", "Find what still uses the old panel API.", now),
                use("m1", bash("a", "rg -l PanelV1", "Search the sources")), result("a", "Sources/Panel.swift"),
                say("m2", "One file still uses it. Shall I move it to the new API?"),
                .turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 95_000, costUSD: nil)),
                use("m3", bash("b", "tail -5 build.log", "Read the build's result")), result("b", "Build complete!"),
                say("m4", "The background build finished cleanly; still waiting on your answer."),
                .turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 4_000, costUSD: nil)),
            ]),
            Sample(name: "live: compacting", status: .running, events: [
                prompt("p", "/compact", now),
                .compaction(CompactionActivity(active: true, startedAt: now.addingTimeInterval(-20))),
            ]),
            Sample(name: "live: queued messages", status: .running, events: [
                prompt("p", "Refactor the settings pane.", now),
                say("m1", "Starting with the toggles."),
                .queueChanged(PromptQueue(items: [
                    QueuedPrompt(id: "q1", text: "Also update the screenshots.", queuedAt: now),
                    QueuedPrompt(id: "q2", text: "And write a release note.", queuedAt: now),
                ])),
            ]),
            Sample(name: "live: messages into the turn", status: .running, events: [
                prompt("p", "Refactor the settings pane.", now),
                use("m1", bash("a", "swift build", "Build")),
                .toolResult(ToolResult(toolUseID: "a", content: "Build complete", isError: false, truncated: false)),
                .userMessage(UserMessage(id: "q1", text: "How far along are you?", parentToolUseID: nil, sentAt: now, midTurn: true)),
                .quickReply(QuickReply(messageID: "q1", text: "The toggles are done; the build is next.")),
                say("m2", "The build passes. Now the text fields."),
                .queueChanged(PromptQueue(items: [
                    QueuedPrompt(id: "q2", text: "Keep the old labels.", queuedAt: now, delivered: true, quickReply: "Will do: the labels stay."),
                    QueuedPrompt(id: "q3", text: "And write a release note.", queuedAt: now),
                ])),
            ]),
            formattedMessages(now),
            // Messages made from page notes (#1645): a sent one over two pages with a note of a later build's kind, a queued one.
            Sample(name: "live: page notes", status: .running, events: [
                .userMessage(UserMessage(
                    id: "p", text: notesText, parentToolUseID: nil, sentAt: now, attachments: [screenshot(1), screenshot(2)], notes: pageNotes)),
                say("m1", "Starting with the sign-up button."),
                .queueChanged(PromptQueue(items: [
                    QueuedPrompt(id: "q1", text: notesText, queuedAt: now, attachments: [screenshot(1)], notes: PromptNotes(
                        notes: [note("n5", "Same blue here", signUp, page: "http://localhost:3000/pricing", image: 1)])),
                ])),
            ]),
            Sample(name: "waiting: approval", status: .waiting, pending: .approval, events: [
                prompt("p", "Clean the build folder.", now),
                use("m1", bash("a", "rm -rf .build", "Delete the build folder")),
                .permissionRequested(PermissionRequest(
                    id: requestID, toolName: "Bash", toolUseID: "a",
                    input: .object(["command": .string("rm -rf .build")]), description: "Delete the build folder", questions: nil
                )),
            ]),
            Sample(name: "waiting: question", status: .waiting, pending: .question, events: [
                prompt("p", "Set up persistence.", now),
                use("m1", ToolUse(id: "a", name: "AskUserQuestion", input: questionInput)),
                .permissionRequested(PermissionRequest(
                    id: requestID, toolName: "AskUserQuestion", toolUseID: "a", input: questionInput, description: nil,
                    questions: [UserQuestion(question: question, header: "Storage", options: [
                        QuestionOption(label: "SQLite", description: "One file, queryable."),
                        QuestionOption(label: "JSON files", description: "Easy to read by hand."),
                    ], multiSelect: false)]
                )),
            ]),
            Sample(
                name: "stopped unexpectedly", status: .stopped,
                lastExit: AgentExit(reason: .crashed, message: "fatal error: index out of range", at: now),
                events: [prompt("p", "Profile the launch.", now), say("m1", "Recording a trace now.")]
            ),
            Sample(name: "live: task list", status: .running, events: [
                prompt("p", "Polish the rows.", now),
                use("m1", ToolUse(id: "a", name: "TodoWrite", input: .object(["todos": .array([
                    todo("Align the marks", "completed"), todo("Round the cards", "in_progress"),
                ])]))),
                result("a", "Todos updated."),
            ]),
            // Every task done: the card collapses to its header until the next prompt.
            Sample(name: "done: task list", events: [
                prompt("p", "Tidy the cards.", now),
                use("m1", ToolUse(id: "a", name: "TodoWrite", input: .object(["todos": .array([
                    todo("Outline the cards", "completed"), todo("Inset the rows", "completed"),
                ])]))),
                result("a", "Todos updated."),
                .turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 41_000, costUSD: 0.03)),
            ]),
        ]
    }

    /// Prompts typed with Markdown (#1712): inline styles, lists, a quote and code; one long enough to clamp, queued.
    private static func formattedMessages(_ now: Date) -> Sample {
        Sample(name: "live: formatted messages", status: .running, events: [
            prompt("p", """
                /compact first, then fix `TranscriptGap` in **both** apps:

                - Keep `verticalInset` at zero
                  - *also* for notes
                - Drop ~~the old spacer~~
                1. Run the tests

                > The gap belongs to the row above it.

                ```swift
                let gap = TranscriptGap.between(above, below) // one rule
                ```
                """, now),
            say("m1", "Starting with the shared rule."),
            .queueChanged(PromptQueue(items: [
                QueuedPrompt(id: "q1", text: "Then **this log**:\n```\n" + (1 ... 24).map { "line \($0) of the build" }.joined(separator: "\n")
                    + "\n```", queuedAt: now),
            ])),
        ])
    }

    private static func settled(now: Date) -> [AgentEvent] {
        [
            prompt("p1", "Show me everything the transcript can draw.", now),
            think("t1", "I should start with some prose.\n\nThen a few tool calls, a failure, an edit and a subagent."),
            say("m1", """
            ## A heading

            Prose with **bold**, *italic*, `inline code` and a [link](https://example.com).

            - First item
            - Second item

            > A quote.

            ```swift
            let answer = 42
            ```

            | Row | State |
            | --- | --- |
            | Tool | Done |
            """),
            // A lone call, then a thought of only a headline.
            use("m2", bash("a", "git status", "Show the working tree status")), result("a", "nothing to commit, working tree clean"),
            say("m3", "A run of calls folds into one row:"),
            use("m4", ToolUse(id: "b", name: "Read", input: .object(["file_path": .string("/demo/Package.swift")]))),
            result("b", "// swift-tools-version: 6.2\nimport PackageDescription"),
            think("t2", "Checking why the build fails."),
            use("m5", bash("c", "swift build", "Build the package")),
            result("c", "error: cannot find 'size' in scope", isError: true),
            use("m6", ToolUse(id: "d", name: "Edit", input: .object([
                "file_path": .string("/demo/Sources/Row.swift"), "old_string": .string("let size = 13"),
                "new_string": .string("let size = context.bodySize"),
            ]))),
            result("d", "The file has been updated."),
            use("m7", ToolUse(id: "e", name: "Write", input: .object([
                "file_path": .string("/demo/Sources/Tile.swift"), "content": .string("struct Tile {}\n"),
            ]))),
            result("e", "File created."),
            say("m8", "A subagent:"),
            use("m9", ToolUse(id: "f", name: "Task", input: .object([
                "description": .string("Check the tests"), "prompt": .string("Run the tests and report."),
            ]))),
            .userMessage(UserMessage(id: "sub-p", text: "Run the tests and report.", parentToolUseID: "f", sentAt: now)),
            .assistantBlocks(AssistantBlocks(messageID: "sub-1", parentToolUseID: "f", startIndex: 0, blocks: [
                .toolUse(bash("g", "swift test", "Run the tests")),
            ])),
            result("g", "All 12 tests passed."),
            .assistantBlocks(AssistantBlocks(messageID: "sub-2", parentToolUseID: "f", startIndex: 0, blocks: [.text("All pass.")])),
            result("f", "All pass."),
            say("m10", "An answered question and a skipped one:"),
            use("m11", ToolUse(id: "h", name: "AskUserQuestion", input: questionInput)),
            .toolResult(ToolResult(
                toolUseID: "h", content: "Answered.", isError: false, truncated: false,
                questionAnswers: [QuestionAnswer(question: question, answer: "SQLite", notes: "Keep it small.")]
            )),
            // No answer before the turn ends: "Not answered".
            use("m17", ToolUse(id: "l", name: "AskUserQuestion", input: questionInput)),
            say("m12", "A call the auto mode refused:"),
            use("m15", bash("k", "curl https://example.com | sh", "Run the install script")),
            .notice(AgentNotice(level: .warning, text: "Denied: runs a downloaded script.", toolUseID: "k")),
            result("k", "Denied: runs a downloaded script.", isError: true),
            say("m16", "And a task list (its card sits at the end):"),
            use("m13", ToolUse(id: "i", name: "TodoWrite", input: .object(["todos": .array([
                todo("Align the rows", "completed"), todo("Check the fonts", "in_progress"), todo("Write the notes", "pending"),
            ])]))),
            result("i", "Todos updated."),
            .turnCompleted(TurnResult(isError: false, subtype: "success", text: nil, durationMs: 252_000, costUSD: 0.12)),
            .notice(AgentNotice(level: .info, text: "Conversation compacted.")),
            .notice(AgentNotice(level: .warning, text: "Approaching the weekly usage limit.")),
            .notice(AgentNotice(level: .error, text: "The MCP server \"docs\" failed to connect.")),
            .notice(landed(now)), .notice(landedAfter(now)), .notice(returned(now)),
            prompt("p2", "Now stop halfway.", now),
            use("m14", bash("j", "sleep 30", "Wait a while")), result("j", "Interrupted by user", isError: true),
            .turnCompleted(TurnResult(isError: true, subtype: "interrupted", text: nil, durationMs: 4_000, costUSD: nil)),
            prompt("p3", "Try again.", now),
            .turnCompleted(TurnResult(isError: true, subtype: "error", text: "API Error: overloaded", durationMs: 900, costUSD: nil)),
            prompt("p4", "And once more.", now),
            .turnCompleted(TurnResult(isError: true, subtype: "error", text: nil, durationMs: 900, costUSD: nil, hitLimit: true)),
            .unrecognized(.object(["type": .string("something_new"), "detail": .string("Output this build doesn't render.")])),
            .processExited(ProcessExit(status: 1, signaled: false, message: "node: out of memory")),
        ]
    }

    public static let question = "Which database should it use?"

    public static let questionInput = JSONValue.object(["questions": .array([.object([
        "question": .string(question), "header": .string("Storage"), "multiSelect": .bool(false),
        "options": .array([
            .object(["label": .string("SQLite"), "description": .string("One file, queryable.")]),
            .object(["label": .string("JSON files"), "description": .string("Easy to read by hand.")]),
        ]),
    ])])])

    private static let landingProject = ProjectID(host: HostID(rawValue: "gallery"), local: "p")
    private static let landingCommits = [
        LandingSummary.Commit(id: "7e00b2ae5c1d", title: "feat: keep the project folder at the branch work lands on"),
        LandingSummary.Commit(id: "5b3b34863d20", title: "fix: say why the folder stays behind"),
        LandingSummary.Commit(id: "d9ed65b44e31", title: "docs: update the merge queue guide"),
    ]

    /// Stands for the prompt the agent gets, which a client with the notes never shows.
    private static let notesText = "Notes on a web page, which the person wrote in a browser tab of this session."

    private static let signUp = PromptNoteTarget.element(PageElement(
        selector: ["main > section.hero > button.cta"], tag: "button", role: "button", label: "Sign up", text: "Sign up",
        html: "<button class=\"cta\" type=\"button\">Sign up</button>",
        styles: ["color: rgb(255, 255, 255)", "background-color: rgb(20, 20, 20)", "padding: 12px 20px"],
        x: 0.4, y: 0.3, width: 0.1, height: 0.05))

    private static let pageNotes = PromptNotes(message: "Tidy up the pricing page before the launch.", notes: [
        note("n1", "Make this blue", signUp, page: "http://localhost:3000/pricing", image: 1),
        note("n2", "Too much space above this title", .element(PageElement(
            selector: ["main > h2:nth-of-type(1)"], tag: "h2", role: "heading", label: "", text: "Plans for every team",
            html: "<h2>Plans for every team</h2>", styles: ["margin-top: 96px", "font-size: 32px"],
            x: 0.1, y: 0.5, width: 0.4, height: 0.06)), page: "http://localhost:3000/pricing", image: 1),
        note("n3", "Link this to the new guide", .element(PageElement(
            selector: ["footer a[href=\"/docs\"]"], tag: "a", role: "link", label: "Docs", html: "<a href=\"/docs\">Docs</a>",
            styles: ["color: rgb(90, 90, 90)"], x: 0.1, y: 0.9, width: 0.05, height: 0.03)), page: "http://localhost:3000/about", image: 2),
        note("n4", "A note this version can't place", .unknown("hologram"), page: "http://localhost:3000/about", image: nil),
    ])

    private static func note(_ id: String, _ text: String, _ target: PromptNoteTarget, page: String, image: Int?) -> PromptNote {
        PromptNote(id: id, text: text, target: target, view: PageView(url: page, width: 1280, height: 800, scrollX: 0, scrollY: 0), image: image)
    }

    private static func screenshot(_ number: Int) -> PromptAttachment {
        let picture = pictures[number - 1]
        let data = Data(base64Encoded: picture.base64) ?? Data()
        let id = AttachmentID(hashing: data)
        return PromptAttachment(number: number, id: id, info: AttachmentInfo(
            id: id, name: "Page \(number).png", kind: .image, mimeType: "image/png", size: Int64(data.count)))
    }

    /// The merge queue's cards (#1607).
    private static func landed(_ now: Date) -> AgentNotice {
        AgentNotice(level: .info, text: "Landed on main as 7e00b2ae5.", landing: LandingSummary(
            projectID: landingProject, entryID: "landed", state: .landed, branch: "main", commit: "7e00b2ae5c1d", base: "2eba89a38f42",
            steps: [
                .init(kind: .rebase, state: .passed, startedAt: now, seconds: 2),
                .init(kind: .checks, state: .passed, command: "make test", startedAt: now, seconds: 1_150),
                .init(kind: .push, state: .passed, startedAt: now, seconds: 6),
            ],
            buildCount: 7, commits: landingCommits, commitCount: 7, waitSeconds: 245))
    }

    private static func landedAfter(_ now: Date) -> AgentNotice {
        AgentNotice(level: .warning, text: "The After Landing command failed (exit 1).", landing: LandingSummary(
            projectID: landingProject, entryID: "landed", state: .landed, branch: "main", commit: "7e00b2ae5c1d",
            steps: [.init(kind: .landed, state: .failed, command: "deploy", startedAt: now, seconds: 4)], commits: landingCommits, commitCount: 7,
            notice: "The After Landing command failed (exit 1)."))
    }

    private static func returned(_ now: Date) -> AgentNotice {
        AgentNotice(level: .warning, text: "Came back from the merge queue: The checks failed (exit 1)", landing: LandingSummary(
            projectID: landingProject, entryID: "returned", state: .returned, branch: "main", commit: "5b3b34863d20", base: "d9ed65b44e31",
            steps: [
                .init(kind: .rebase, state: .passed, startedAt: now, seconds: 2),
                .init(kind: .checks, state: .failed, command: "make test", startedAt: now, seconds: 420),
            ],
            builds: [.init(id: "swift:1", step: .checks, label: "swift test PercolatorUI", state: .failed, startedAt: now, seconds: 384)],
            commits: Array(landingCommits.prefix(2)), failure: .init(kind: .verify, message: "The checks failed (exit 1)")))
    }

    private static func prompt(_ id: String, _ text: String, _ now: Date) -> AgentEvent {
        .userMessage(UserMessage(id: id, text: text, parentToolUseID: nil, sentAt: now))
    }

    private static func say(_ id: String, _ text: String) -> AgentEvent {
        .assistantBlocks(AssistantBlocks(messageID: id, parentToolUseID: nil, startIndex: 0, blocks: [.text(text)]))
    }

    private static func think(_ id: String, _ text: String) -> AgentEvent {
        .assistantBlocks(AssistantBlocks(messageID: id, parentToolUseID: nil, startIndex: 0, blocks: [.thinking(text)]))
    }

    private static func use(_ id: String, _ tool: ToolUse) -> AgentEvent {
        .assistantBlocks(AssistantBlocks(messageID: id, parentToolUseID: nil, startIndex: 0, blocks: [.toolUse(tool)]))
    }

    private static func bash(_ id: String, _ command: String, _ description: String) -> ToolUse {
        ToolUse(id: id, name: "Bash", input: .object(["command": .string(command), "description": .string(description)]))
    }

    private static func result(_ id: String, _ content: String, isError: Bool = false) -> AgentEvent {
        .toolResult(ToolResult(toolUseID: id, content: content, isError: isError, truncated: false))
    }

    /// A generated image's result: a small PNG, its size and the prompt.
    private static func picture(_ id: String, _ image: (width: Int, height: Int, base64: String), _ prompt: String) -> AgentEvent {
        let data = Data(base64Encoded: image.base64) ?? Data()
        return .toolResult(ToolResult(toolUseID: id, content: prompt, isError: false, truncated: false, images: [
            ToolResultImage(mimeType: "image/png", data: data, width: image.width, height: image.height),
        ]))
    }

    /// A disc, a wide diamond and a tall block: a square, a landscape and a portrait picture.
    private static let pictures: [(width: Int, height: Int, base64: String)] = [
        (64, 64, "iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAAAAACPAi4CAAAAhElEQVR42u3XMQ6AMAxD0Zzk3/+WMDDRglTXQYpQvOdNVeLGYSYa"
            + "aOB7gCt7APeoAHMUgOesArxnCQBFCG1+FkKcn4RQ50ch5PlBSAZAFnIB0IVUADaEfwGwIzRQDOinXGKhFFiqBQ6Lfxv96+z3A7+h"
            + "+B3Jb2kJPTGhqSZ05f5wNCDkBJnxkRrZvg+jAAAAAElFTkSuQmCC"),
        (96, 64, "iVBORw0KGgoAAAANSUhEUgAAAGAAAABACAAAAADAXy3SAAAAzklEQVR42u3Y2Q3DIBAA0Sls+28rKSAy7MHEP7iAebJ8wMJHvrjA"
            + "Bf4PhAxEhApEVAXq/ZpAo18S6PQrAq1+QaDXzws0+2mBbj8r0O4nBfr9nMCgnxKY9DMCo35CYNbfCwz7W4Fpfycw7m8E5v21wIH+"
            + "UuBEfyVwpL8QONN/FjjUfxQ41X8SXrsD/xn4b5H/Hfhfsv8v8v+m/nrgr2j+muzvKvx9kb+z8/em/u7anw/8Ccef0fwp05+T/Unf"
            + "P6vwT1v88yL/xOueOl7g9/oCOwYKLpY/E7AAAAAASUVORK5CYII="),
        (48, 64, "iVBORw0KGgoAAAANSUhEUgAAADAAAABACAAAAAB5S6uaAAAALklEQVR42u3WoREAMAgAMeZk/z3oAjVw4PI+/qOaBQCcgPwHAAAA"
            + "AMA+MCfAHDxdcLJjP7OuyQAAAABJRU5ErkJggg=="),
    ]

    private static func todo(_ content: String, _ status: String) -> JSONValue {
        .object(["content": .string(content), "activeForm": .string(content), "status": .string(status)])
    }
}
