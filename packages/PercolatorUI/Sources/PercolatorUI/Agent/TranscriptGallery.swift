import Foundation
import PercolatorClient
import PercolatorProtocol

/// The transcript row gallery (#1439): every archetype (line, card, request card, content block) and prose/prompt in
/// every state, as rows built the way the agent surface builds them. Fixtures come from `TranscriptGallerySamples`
/// (Protocol), the events the demo home's "transcript gallery" project shows (`scripts/demo-sidebar.sh`); what isn't an
/// agent event (a prompt on its way, a paused queue, answers, slot jobs, spawn plans) is added on top here.
/// Expanded/collapsed and folded/unfolded aren't data: every layout holds both (`RowLayout.collapsedHeight`, folds).
/// `TranscriptGalleryTests` holds `coverage` to the fixtures; spec `docs/internals/transcript-style.md` Gallery.
@MainActor
enum TranscriptGallery {
    struct Entry: Sendable {
        /// The sample's session name, or what the entry adds on top.
        let name: String
        let rows: [TranscriptRow]
    }

    /// THE list of archetype states the gallery must draw. A new `TranscriptRow` case or state adds its key here, a
    /// branch in `keys(of:)` and a fixture covering it.
    static let coverage: [String] = [
        "prompt.sent", "prompt.sending", "prompt.queued", "prompt.queued.paused", "prompt.queued.delivered", "prompt.midTurn", "prompt.subagent", "prompt.formatted",
        "prompt.notes", "prompt.notes.queued", "prompt.notes.unknown",
        "prose.done", "prose.streaming", "prose.quickReply",
        "line.thinking.done", "line.thinking.streaming",
        "line.tool.running", "line.tool.done", "line.tool.failed", "line.tool.denied", "line.tool.abandoned",
        "line.tool.decision",
        "line.tool.job", "line.tool.job.waiting",
        "line.activity.working", "line.activity.thinking", "line.activity.writing",
        "line.turn.done", "line.turn.interrupted", "line.turn.error", "line.turn.limit",
        "line.notice.info", "line.notice.warning", "line.notice.error",
        "line.exit", "line.agentExit",
        "line.turnFold", "line.turnFold.live", "line.turnFold.failed", "line.turnFold.woken", "line.turnFold.partial",
        "card.toolGroup", "card.toolGroup.live", "card.subagent", "card.questionRecord",
        "card.questionRecord.unanswered", "card.compaction",
        "card.landing.landed", "card.landing.returned", "card.landing.after",
        "card.todos", "card.todos.live", "card.todos.done",
        "request.approval", "request.question", "request.spawn", "request.project", "request.mergeQueue",
        "content.code", "content.table", "content.diff", "content.output", "content.output.loading", "content.output.failed", "content.output.gone", "content.raw", "content.imagePlaceholder",
        "content.gallery", "content.gallery.single", "content.gallery.generating",
    ]

    /// The keys `row` draws (a group's members and a subagent's rows too). Exhaustive: a new case doesn't compile here.
    static func keys(of row: TranscriptRow) -> Set<String> {
        switch row {
        case .prompt(let message):
            Set([message.parentToolUseID != nil ? "prompt.subagent" : message.midTurn == true ? "prompt.midTurn" : "prompt.sent"])
                .union(message.parentToolUseID == nil && PromptMarkdown.blocks(text: message.text).count > 1 ? ["prompt.formatted"] : [])
                .union(notesKeys(message.notes, queued: false))
        case .sending: ["prompt.sending"]
        case .queued(let prompt, let paused):
            Set([prompt.isDelivered ? "prompt.queued.delivered" : paused ? "prompt.queued.paused" : "prompt.queued"])
                .union(notesKeys(prompt.notes, queued: true))
        case .quickReply: ["prose.quickReply"]
        case .text(_, let text, let isStreaming, _, _): contentKeys(text).union([isStreaming ? "prose.streaming" : "prose.done"])
        case .thinking(_, _, let isStreaming): [isStreaming ? "line.thinking.streaming" : "line.thinking.done"]
        case .tool(let tool): keys(of: tool)
        case .toolGroup(let group):
            group.members.reduce(into: Set(group.live == nil ? ["card.toolGroup"] : ["card.toolGroup", "card.toolGroup.live"])) {
                switch $1 {
                case .tool(let tool): $0.formUnion(keys(of: tool))
                case .thought(_, _, let isStreaming): $0.insert(isStreaming ? "line.thinking.streaming" : "line.thinking.done")
                }
            }
        case .turn(_, let result, _):
            if result.hitLimit == true {
                ["line.turn.limit"]
            } else {
                [result.subtype == "interrupted" ? "line.turn.interrupted" : result.isError ? "line.turn.error" : "line.turn.done"]
            }
        case .exit: ["line.exit"]
        case .turnFold(let fold):
            Set([fold.isLive ? "line.turnFold.live" : "line.turnFold"] + (fold.failed > 0 ? ["line.turnFold.failed"] : [])
                + (fold.isWoken ? ["line.turnFold.woken"] : []) + (fold.isPartial ? ["line.turnFold.partial"] : []))
        case .turnGallery(let gallery):
            Set([gallery.images.count > 1 ? "content.gallery" : "content.gallery.single"]
                + (gallery.images.contains { $0.picture == nil } ? ["content.gallery.generating"] : []))
        case .agentExit: ["line.agentExit"]
        case .notice: ["content.raw"]
        case .agentNotice(_, let notice):
            [notice.landing.flatMap(LandingCard.init).map { "card.landing.\($0.kind.rawValue)" } ?? "line.notice.\(notice.level.rawValue)"]
        case .activity(let activity):
            switch activity.status {
            case .working: ["line.activity.working"]
            case .thinking: ["line.activity.thinking"]
            case .writing: ["line.activity.writing"]
            case .compacting: ["card.compaction"]
            }
        case .todos(let card): [card.allDone ? "card.todos.done" : card.isLive ? "card.todos.live" : "card.todos"]
        case .pendingQuestion(let pending):
            switch pending.payload {
            case .questions: ["request.question"]
            case .request: ["request.approval"]
            case .spawn: ["request.spawn"]
            case .project: ["request.project"]
            case .merge: ["request.mergeQueue"]
            }
        }
    }

    /// A message made from notes (#1645): sent or waiting, and with a note of a kind this build doesn't know.
    private static func notesKeys(_ notes: PromptNotes?, queued: Bool) -> Set<String> {
        guard let notes else { return [] }
        let unknown = notes.notes.contains { if case .unknown = $0.target { true } else { false } }
        return Set([queued ? "prompt.notes.queued" : "prompt.notes"] + (unknown ? ["prompt.notes.unknown"] : []))
    }

    private static func keys(of tool: ToolRow) -> Set<String> {
        var keys: Set<String> = []
        if tool.denial != nil {
            keys.insert("line.tool.denied")
        } else if tool.result?.isError == true {
            keys.insert("line.tool.failed")
        } else if tool.result != nil {
            keys.insert("line.tool.done")
        } else if tool.isAbandoned {
            keys.insert("line.tool.abandoned")
            if tool.name == "AskUserQuestion" { keys.insert("card.questionRecord.unanswered") }
        } else {
            keys.insert("line.tool.running")
        }
        if tool.decision != nil { keys.insert("line.tool.decision") }
        if let job = tool.job { keys.insert(job.isWaiting ? "line.tool.job.waiting" : "line.tool.job") }
        if tool.result?.questionAnswers?.isEmpty == false { keys.insert("card.questionRecord") }
        if ["Edit", "Write", "MultiEdit"].contains(tool.name) { keys.insert("content.diff") }
        if tool.result != nil, !ToolSummary.isSubagent(tool.name), QuestionRecord.make(for: tool) == nil,
           UnifiedDiff.blocks(for: tool).isEmpty, !tool.resultRepeatsDenial {
            switch tool.result?.loadProblem {
            case .failed: keys.insert("content.output.failed")
            case .gone: keys.insert("content.output.gone")
            case nil: keys.insert(tool.result?.leftOut == true ? "content.output.loading" : "content.output")
            }
        }
        if ToolLayout.showsGeneratedImage(tool), tool.result == nil { keys.insert("content.imagePlaceholder") }
        if !tool.children.isEmpty { keys.insert("card.subagent") }
        for child in tool.children { keys.formUnion(Self.keys(of: child)) }
        return keys
    }

    /// The content blocks a reply's Markdown draws.
    private static func contentKeys(_ text: String) -> Set<String> {
        AgentMarkdown.parse(text, imageScheme: nil).reduce(into: []) { keys, block in
            switch block {
            case .code: keys.insert("content.code")
            case .table: keys.insert("content.table")
            default: break
            }
        }
    }

    /// The gallery: each sample's rows, then what isn't an agent event built on those rows.
    static func entries(now: Date) -> [Entry] {
        let samples = TranscriptGallerySamples.samples(now: now)
        var entries = samples.map { Entry(name: $0.name, rows: rows(of: $0, now: now)) }
        func sample(_ name: String) -> [TranscriptRow] { entries.first { $0.name == name }?.rows ?? [] }
        let sessionID = SessionID(host: HostID(rawValue: "gallery"), local: "s")
        entries += [
            Entry(name: "client: sending", rows: sample("live: percolating") + [
                .sending(UserMessage(id: "sending", text: "Also check the logs.", parentToolUseID: nil, sentAt: nil)),
            ]),
            Entry(name: "client: paused queue", rows: sample("live: queued messages").map { row in
                if case .queued(let prompt, _) = row { .queued(prompt, paused: true) } else { row }
            }),
            Entry(name: "client: answered approval", rows: DecisionMarkInsertion.rows(
                sample("every settled row"), marks: ["a": .allowed]
            )),
            // #1704: steps whose output the window left out, being fetched, failed and gone.
            Entry(name: "client: output left out", rows: [ToolResult.LoadProblem?.none, .failed, .gone].enumerated().map { index, problem in
                var result = ToolResult(toolUseID: "left-out-\(index)", content: "", isError: false, truncated: false).markedLeftOut
                result.loadProblem = problem
                return .tool(ToolRow(id: result.toolUseID, name: "Bash", input: .object(["command": .string("swift test")]), result: result, children: []))
            }),
            Entry(name: "client: slot job", rows: sample("live: running tools").map { row in
                ToolJobRules.apply(ToolJob(line: "swift test · 3 of 12 suites", status: nil, isWaiting: false), toolID: "b", to: row)
            }),
            Entry(name: "client: slot job waiting", rows: sample("live: running tools").map { row in
                ToolJobRules.apply(ToolJob(line: "Queued behind 2 jobs", status: "Waiting for a slot", isWaiting: true),
                                   toolID: "b", to: row)
            }),
            // #1508: the agent surface folds each turn's work; these show the fold closed, running and opened.
            Entry(name: "client: folded turn", rows: TurnFolding.rows(sample("every settled row"), isExpanded: { _ in false },
                                                                    isTurnActive: false)),
            Entry(name: "client: folded running turn", rows: TurnFolding.rows(
                // The first settled turn as if it still ran: up to its footer.
                Array(sample("every settled row").prefix { if case .turn = $0 { false } else { true } }),
                isExpanded: { _ in false }, isTurnActive: true
            )),
            // #1610: a running turn whose first rows, its prompt's too, aren't loaded.
            Entry(name: "client: cut running turn", rows: TurnFolding.rows(
                Array(sample("every settled row").prefix { if case .turn = $0 { false } else { true } }.drop(while: TurnFolding.isPrompt)),
                isExpanded: { _ in false }, isTurnActive: true,
                cut: CutTurn(prompt: UserMessage(id: "cut-prompt", text: "Fix the flaky tests", parentToolUseID: nil, sentAt: now.addingTimeInterval(-11_000)))
            )),
            // A turn the agent was woken for after it answered: its own line, with a bell, under the prompt's answer.
            Entry(name: "client: followed up", rows: TurnFolding.rows(
                sample("done: followed up"), isExpanded: { _ in false }, isTurnActive: false
            )),
            // #1522: a turn's generated images under its reply, outside the fold.
            Entry(name: "client: generated images", rows: TurnFolding.rows(
                sample("done: generated images"), isExpanded: { _ in false }, isTurnActive: false
            )),
            Entry(name: "client: generating an image", rows: TurnFolding.rows(
                sample("live: generating an image"), isExpanded: { _ in false }, isTurnActive: true
            )),
            Entry(name: "waiting: spawn plan", rows: [.pendingQuestion(PendingQuestion(spawn: PendingSpawnPlan(
                sessionID: sessionID, sessionName: "transcript style", plan: SpawnPlan(
                    id: "plan", summary: "Split the epic", items: [
                        SpawnPlanItem(id: "i1", title: "Row gallery", purpose: "Every archetype in every state"),
                        SpawnPlanItem(id: "i2", title: "Style guard", purpose: "No literal radii outside the style"),
                        SpawnPlanItem(id: "i3", title: "Review", purpose: "A second pair of eyes on the diff", workspace: .session),
                    ], requestedAt: now
                )
            )))]),
            Entry(name: "waiting: a project", rows: [.pendingQuestion(PendingQuestion(project: PendingProjectRequest(
                sessionID: sessionID, sessionName: "transcript style", request: ProjectRequest(
                    id: "project", kind: .clone, url: "https://github.com/acme/widgets", reason: "The fix belongs in the shared widgets.", requestedAt: now)
            )))]),
            Entry(name: "waiting: merge queue", rows: [.pendingQuestion(PendingQuestion(merge: mergeConsent(id: "first", verify: "make test")))]),
            Entry(name: "waiting: merge queue, no command", rows: [.pendingQuestion(PendingQuestion(merge: mergeConsent(id: "empty", verify: nil)))]),
            Entry(name: "waiting: how work lands", rows: [.pendingQuestion(PendingQuestion(merge: mergeConsent(
                id: "method", verify: "make test", landed: "scripts/deploy.sh", asksMethod: true)))]),
            // The project's settings name the command: shown, not edited; and the approval it replaces.
            Entry(name: "waiting: merge queue, configured", rows: [.pendingQuestion(PendingQuestion(merge: mergeConsent(
                id: "configured", verify: "scripts/verify.sh --all", isConfigured: true,
                landed: "scripts/deploy.sh --all", replaces: MergeQueueConsent(destination: mergeDestination, verify: "make test", approvedAt: now)
            )))]),
        ]
        return entries
    }

    private static let mergeDestination = MergeQueueDestination(remote: "origin", url: "git@github.com:acme/app.git", branch: "main")

    private static func mergeConsent(
        id: String, verify: String?, isConfigured: Bool = false, landed: String? = nil, replaces: MergeQueueConsent? = nil, asksMethod: Bool = false
    ) -> PendingMergeConsent {
        let host = HostID(rawValue: "gallery")
        return PendingMergeConsent(projectID: ProjectID(host: host, local: "p"), projectName: "app", request: MergeQueueConsentRequest(
            id: id, destination: mergeDestination, verify: verify, isConfigured: isConfigured, landed: landed, replaces: replaces,
            asksMethod: asksMethod, sessionID: SessionID(host: host, local: "s"), requestedAt: Date(timeIntervalSince1970: 0)))
    }

    /// `sample`'s rows as the agent surface builds them: grouped, with the live row, the task card and pending cards.
    static func rows(of sample: TranscriptGallerySamples.Sample, now: Date) -> [TranscriptRow] {
        var conversation = Conversation()
        for event in sample.events { conversation.apply(event) }
        let active = sample.status == .running || sample.status == .waiting
        let activity = AgentActivity(
            isTurnActive: active, lastExit: sample.lastExit, isWaiting: sample.status == .waiting,
            turnStartedAt: sample.status == .running ? now.addingTimeInterval(-95) : nil
        )
        let rows = TranscriptBuilder.rows(from: conversation, activity: activity, now: now, markingForkPoints: true,
                                          showingActivity: true, groupingToolCalls: true)
        let carded = TodoCardInsertion.rows(rows, placement: TodoState.placement(in: conversation), isTurnActive: active)
        return PendingQuestionInsertion.rows(carded, pending: conversation.pendingRequests, isTurnActive: active)
    }
}
