import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// The Codex provider (#224) end to end against the REAL `codex` CLI through a real `Daemon` (its `SessionManager`,
/// `AgentSupervisor`, `AgentRunner`, `CodexConnection`, the Codex catalog prober, the PTY hand-off and history readers).
///
/// It SPENDS CODEX TOKENS (a dozen short turns at low effort on the cheapest listed model, a few cents) and uses the
/// person's own Codex login (the default `CODEX_HOME`, `~/.codex`; threads land in `~/.codex/sessions`, and Codex records
/// the temp workspace as trusted in `~/.codex/config.toml`, as the fixture recorder does). Everything Percolator keeps goes
/// to a throwaway `PERCOLATOR_HOME` and a temp git repository, both removed at the end. Skipped unless asked for:
///
///     PERCOLATOR_REAL_CODEX=1 scripts/test.sh PercolatorCore --filter RealCodex 2>&1 | xcsift -f toon -E
///
/// `PERCOLATOR_REAL_CODEX_BINARY` overrides the binary (default `/opt/homebrew/bin/codex`); `PERCOLATOR_REAL_CODEX_LOG`
/// names a file the observations are also written to (they are always printed, `[real-codex]` lines). One test drives
/// every scenario in one workspace, in order (each records PASS/FAIL/NOT-DRIVEN and the run goes on after a failure):
/// version gate, catalog probe, a turn, tools and approvals, interrupt, resume, writer conflict, hand-off, rebuild after
/// a daemon restart. Assertions are about structure (thread ids, results, rows), never the model's exact wording.
///
/// The hand-off types into Codex's TUI only once its plain composer shows: a menu (its update prompt, whose first entry
/// "Update now" runs `brew upgrade --cask codex`, or a trust prompt) makes the scenario NOT-DRIVEN with nothing typed. Any
/// codex version is expected available (the capability check); one outside `CodexProvider.testedVersions` is noted.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_REAL_CODEX"] == "1"), .timeLimit(.minutes(20)))
struct RealCodexTests {
    static let binary = ProcessInfo.processInfo.environment["PERCOLATOR_REAL_CODEX_BINARY"] ?? "/opt/homebrew/bin/codex"
    static let turnTimeout: Duration = .seconds(180)

    @Test(.timeLimit(.minutes(20)))
    func theRealCodexRunsThroughTheDaemon() async throws {
        let run = try await Run.make()
        defer { run.cleanUp() }
        await run.all()
        run.finish()
    }
}

/// Whether a Codex TUI screen shows anything but the plain composer: a menu or prompt that Return (or typed text) would
/// answer. Matched with whitespace removed (cursor moves between letters come out as spaces, or nothing): known phrases of
/// the update and trust prompts, and any selected numbered entry (`› 1.`, `❯ 2.`), whatever the menu is.
enum CodexTUIGuard {
    static let phrases = [
        "Updateavailable", "Updatenow", "brewupgrade", "npminstall", "Skipuntilnextversion", "Releasenotes",
        "Doyoutrust", "Trustthis", "Pressentertocontinue", "Pressentertoconfirm",
    ]

    /// What blocks typing, or nil for a plain composer.
    static func blocker(in screen: String) -> String? {
        let flat = String(screen.filter { !$0.isWhitespace })
        if let phrase = phrases.first(where: { flat.localizedCaseInsensitiveContains($0) }) { return phrase }
        if let range = flat.range(of: #"[›❯]\d+\."#, options: .regularExpression) { return String(flat[range]) }
        return nil
    }
}

/// Always runs: the hand-off guard is pure.
@Suite(.timeLimit(.minutes(1))) struct CodexTUIGuardTests {
    @Test func theUpdateMenuBlocks() {
        let screen = "  ✨ Update available! 0.165.0 -> 0.166.0\n\n› 1. Update now (runs `brew upgrade --cask codex`)\n  2. Skip\n"
        #expect(CodexTUIGuard.blocker(in: screen) != nil)
    }

    @Test func splitWordsStillBlock() {
        #expect(CodexTUIGuard.blocker(in: "U p d a t e  n o w") == "Updatenow")
        #expect(CodexTUIGuard.blocker(in: "Do you\n trust the files in this folder?") == "Doyoutrust")
    }

    @Test func anySelectedNumberedEntryBlocks() {
        #expect(CodexTUIGuard.blocker(in: "Pick one\n❯ 2. Something new") == "❯2.")
        #expect(CodexTUIGuard.blocker(in: "›  12. Other") == "›12.")
    }

    @Test func aPlainComposerDoesNotBlock() {
        let screen = "› Reply with exactly: resumed\n\n• resumed\n\n› Reply with exactly: ping\n\n  GPT-6.1-Sol low · 100% context left"
        #expect(CodexTUIGuard.blocker(in: screen) == nil)
    }
}

// MARK: - The run

private struct NotDriven: Error {
    let reason: String
}

/// What the run noted, per scenario.
private final class Notes: Sendable {
    struct Outcome: Sendable {
        let number: Int
        let title: String
        var verdict: String
        var failures: [String]
    }

    let lines = Mutex<[String]>([])
    let outcomes = Mutex<[Outcome]>([])

    func note(_ text: String) {
        print("[real-codex] \(text)")
        lines.withLock { $0.append(text) }
    }

    /// Records a failed check under the current scenario (and as a test issue).
    func failed(_ text: String, sourceLocation: SourceLocation) {
        note("  FAILED: \(text)")
        outcomes.withLock { $0[$0.count - 1].failures.append(text) }
        Issue.record(Comment(rawValue: text), sourceLocation: sourceLocation)
    }
}

private final class Run: Sendable {
    let temp: TempDir
    let paths: PercolatorPaths
    let repo: URL
    let environment: [String: String]
    let registry = ProcessGroupRegistry()
    let notes = Notes()
    let daemon = Mutex<Daemon?>(nil)
    let configHashBefore: Data?
    /// The agent the scenarios share, and what they learned along the way.
    let state = Mutex(Shared())

    struct Shared {
        var session: Session?
        var thread: String?
        var model: String?
        var effort: String?
        /// Prompts Codex never got (refused before a turn), so a rebuild can't show them.
        var refusedPrompts: [String] = []
        /// Prompts typed into a hand-off TUI: the mirror publishes no turn result for them, a rebuild does.
        var handoffPrompts: [String] = []
    }

    private init(temp: TempDir, paths: PercolatorPaths, repo: URL, environment: [String: String], configHash: Data?) {
        self.temp = temp
        self.paths = paths
        self.repo = repo
        self.environment = environment
        configHashBefore = configHash
    }

    static func make() async throws -> Run {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "realcodex")
        // Claude is pointed nowhere, so its prober and nothing else of Claude's ever starts.
        let config = #"{"claude": {"binaryPath": "\#(temp.url.path)/no-claude"}, "codex": {"binaryPath": "\#(RealCodexTests.binary)"}}"#
        try config.write(to: paths.configFile, atomically: true, encoding: .utf8)
        let home = NSHomeDirectory()
        let environment = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home, "USER": NSUserName(),
            "LANG": "en_US.UTF-8", "TMPDIR": NSTemporaryDirectory(),
        ]
        return Run(temp: temp, paths: paths, repo: repo, environment: environment, configHash: Self.codexConfigHash())
    }

    static func codexConfigHash() -> Data? {
        FileManager.default.contents(atPath: NSHomeDirectory() + "/.codex/config.toml")
    }

    func startDaemon() async throws -> Daemon {
        let environment = environment
        let made = try await Daemon(
            paths: paths, version: "real-codex", environment: { environment }, terminalShell: nil, registry: registry, catalogProbe: true
        )
        try await made.start()
        daemon.withLock { $0 = made }
        return made
    }

    var current: Daemon {
        get throws {
            guard let daemon = daemon.withLock({ $0 }) else { throw NotDriven(reason: "no daemon") }
            return daemon
        }
    }

    func cleanUp() {
        registry.killAll()
        temp.remove()
    }

    // MARK: Checks

    @discardableResult
    func check(_ condition: Bool, _ text: String, sourceLocation: SourceLocation = #_sourceLocation) -> Bool {
        if condition { notes.note("  ok: \(text)") } else { notes.failed(text, sourceLocation: sourceLocation) }
        return condition
    }

    func note(_ text: String) { notes.note("  \(text)") }

    func scenario(_ number: Int, _ title: String, _ body: () async throws -> Void) async {
        notes.note("== \(number). \(title)")
        notes.outcomes.withLock { $0.append(Notes.Outcome(number: number, title: title, verdict: "", failures: [])) }
        var verdict: String
        do {
            try await body()
            verdict = "PASS"
        } catch let error as NotDriven {
            notes.note("  NOT DRIVEN: \(error.reason)")
            verdict = "NOT-DRIVEN"
        } catch {
            notes.failed("threw \(String(describing: error))", sourceLocation: #_sourceLocation)
            verdict = "FAIL"
        }
        notes.outcomes.withLock { outcomes in
            if !outcomes[outcomes.count - 1].failures.isEmpty, verdict != "NOT-DRIVEN" { verdict = "FAIL" }
            outcomes[outcomes.count - 1].verdict = verdict
        }
        notes.note("-> \(number). \(verdict)")
    }

    func finish() {
        let after = Self.codexConfigHash()
        notes.note("~/.codex/config.toml \(after == configHashBefore ? "unchanged" : "CHANGED (Codex recorded the temp workspace's trust, as the fixture recorder's runs did)")")
        notes.note("== Summary")
        for outcome in notes.outcomes.withLock({ $0 }) {
            notes.note("\(outcome.number). \(outcome.verdict) \(outcome.title)\(outcome.failures.isEmpty ? "" : ": " + outcome.failures.joined(separator: "; "))")
        }
        if let log = ProcessInfo.processInfo.environment["PERCOLATOR_REAL_CODEX_LOG"] {
            let text = notes.lines.withLock { $0 }.joined(separator: "\n") + "\n"
            try? text.write(toFile: log, atomically: true, encoding: .utf8)
        }
    }

    // MARK: Helpers

    func session() throws -> Session {
        guard let session = state.withLock({ $0.session }) else { throw NotDriven(reason: "no Codex session (scenario 3 didn't create one)") }
        return session
    }

    func agentID() throws -> AgentID { try session().agents[0].id }

    func agent() async throws -> Agent? {
        let daemon = try current
        return await daemon.manager.store.session(try session().id)?.agents.first
    }

    func conversation() async throws -> Conversation {
        try await current.agents.conversation(of: try agentID())
    }

    func eventually(timeout: Duration = RealCodexTests.turnTimeout, _ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !(await condition()) {
            if ContinuousClock.now >= deadline { return false }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return true
    }

    static func results(_ items: some Sequence<ConversationItem>) -> [TurnResult] {
        items.compactMap { if case .turnResult(let result) = $0 { result } else { nil } }
    }

    static func userTexts(_ items: some Sequence<ConversationItem>) -> [String] {
        items.compactMap { if case .user(let message) = $0, message.parentToolUseID == nil { message.text } else { nil } }
    }

    static func assistantTexts(_ items: some Sequence<ConversationItem>) -> [String] {
        items.compactMap { item -> String? in
            guard case .assistant(let message) = item, message.parentToolUseID == nil else { return nil }
            let texts = message.blocks.compactMap { if case .text(let text) = $0 { text } else { nil } }
            return texts.isEmpty ? nil : texts.joined(separator: "\n")
        }
    }

    static func toolUses(_ items: some Sequence<ConversationItem>) -> [ToolUse] {
        items.flatMap { item -> [ToolUse] in
            guard case .assistant(let message) = item else { return [] }
            return message.blocks.compactMap { if case .toolUse(let use) = $0 { use } else { nil } }
        }
    }

    static func kinds(_ items: some Sequence<ConversationItem>) -> [String] {
        items.map { item in
            switch item {
            case .user: "user"
            case .assistant(let message):
                "assistant[" + message.blocks.map { block in
                    switch block {
                    case .text: "text"
                    case .thinking: "thinking"
                    case .toolUse(let use): "tool:\(use.name)"
                    case .other(let name): "other:\(name)"
                    }
                }.joined(separator: ",") + "]"
            case .turnResult(let result): "result:\(result.subtype)"
            case .processExit: "processExit"
            case .notice(let notice): "notice:\(notice.level.rawValue)"
            case .unrecognized: "unrecognized"
            }
        }
    }

    static func excerpt(_ text: String, _ limit: Int = 160) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: "\\n")
        return flat.count <= limit ? flat : String(flat.prefix(limit)) + "…"
    }

    enum ApprovalPolicy {
        case allow, deny, none
    }

    struct TurnOutcome {
        var items: [ConversationItem]
        var toolResults: [String: ToolResult]
        var approvals: [PermissionRequest]
        var result: TurnResult? { Run.results(items).last }
        var reply: String { Run.assistantTexts(items).joined(separator: "\n") }
    }

    /// Sends `text` and waits for the turn's result (answering approvals per `policy`); the items it added.
    func turn(_ text: String, approvals policy: ApprovalPolicy = .allow, timeout: Duration = RealCodexTests.turnTimeout) async throws -> TurnOutcome {
        let daemon = try current
        let agentID = try agentID()
        let before = await daemon.agents.conversation(of: agentID).items.count
        let started = ContinuousClock.now
        try await daemon.manager.prompt(AgentPromptParams(agentID: agentID, text: text))
        let answered = Mutex<[PermissionRequest]>([])
        let done = await eventually(timeout: timeout) {
            let conversation = await daemon.agents.conversation(of: agentID)
            for request in conversation.pendingRequests where !answered.withLock({ $0.contains { $0.id == request.id } }) {
                answered.withLock { $0.append(request) }
                switch policy {
                case .allow: try? await daemon.agents.respond(to: request.id, from: agentID, with: .allow)
                case .deny: try? await daemon.agents.respond(to: request.id, from: agentID, with: .deny(message: nil))
                case .none: break
                }
            }
            let new = conversation.items.dropFirst(min(before, conversation.items.count))
            guard !Run.results(new).isEmpty, await !daemon.agents.isInTurn(agentID) else { return false }
            return await daemon.manager.store.session(containingAgent: agentID)?.agents.first { $0.id == agentID }?.turn == nil
        }
        let conversation = await daemon.agents.conversation(of: agentID)
        let outcome = TurnOutcome(
            items: Array(conversation.items.dropFirst(min(before, conversation.items.count))), toolResults: conversation.toolResults,
            approvals: answered.withLock { $0 }
        )
        note("turn \"\(Self.excerpt(text, 80))\": \(done ? "settled" : "TIMED OUT") in \(ContinuousClock.now - started); rows \(Self.kinds(outcome.items))")
        note("reply: \(Self.excerpt(outcome.reply))")
        for case .unrecognized(let payload) in outcome.items { note("unrecognized row: \(Self.excerpt(String(describing: payload), 200))") }
        check(done, "the turn ended within \(timeout)")
        return outcome
    }

    func setSettings(_ settings: AgentSettings) async throws {
        let agent = try await current.manager.setAgentSettings(SetAgentSettingsParams(agentID: try agentID(), settings: settings))
        note("settings \(String(describing: settings)) -> effective \(String(describing: agent.effective))")
    }

    // MARK: Scenarios

    func all() async {
        await scenario(1, "Capability check: Codex available") { try await versionGate() }
        await scenario(2, "Catalog probe: Codex models in the daemon's catalog") { try await catalogProbe() }
        await scenario(3, "A real turn") { try await realTurn() }
        await scenario(4, "A turn with a tool (approvals)") { try await toolTurn() }
        await scenario(5, "Interrupt") { try await interrupt() }
        await scenario(6, "Resume after the runner is torn down") { try await resume() }
        await scenario(9, "Writer conflict: another writer holds the thread") { try await writerConflict() }
        await scenario(8, "Hand-off: codex resume TUI, mirror, return") { try await handoff() }
        await scenario(7, "Rebuild after a daemon restart") { try await rebuild() }
        if let daemon = daemon.withLock({ $0 }) { await daemon.stop() }
    }

    func versionGate() async throws {
        let daemon = try await startDaemon()
        let store = await daemon.manager.store
        let available = await eventually(timeout: .seconds(30)) { await store.snapshot.providers.first { $0.id == .codex }?.available == true }
        let info = await store.snapshot.providers.first { $0.id == .codex }
        note("codex ProviderInfo: available \(info?.available ?? false), version \(info?.version ?? "nil"), reason \(info?.unavailableReason ?? "nil")")
        note("modes \(info?.permissionModes.map(\.value) ?? []), efforts \(info?.effortLevels ?? [])")
        check(available, "Codex is available")
        // Any version: availability is the capability check; the tested range is informational.
        let version = info?.version.flatMap { CodexVersion.parse("codex-cli \($0)") }
        check(version != nil, "the version is reported")
        if let version {
            note("codex \(version) is \(CodexProvider.testedVersions.contains(version) ? "inside" : "outside") the tested range (informational)")
        }
        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        await client.close()
        check(welcome.snapshot.providers.first { $0.id == .codex }?.available == true, "a client's Welcome lists Codex as available")
    }

    func catalogProbe() async throws {
        let daemon = try current
        let store = await daemon.manager.store
        let probed = await eventually(timeout: .seconds(90)) { await !(store.snapshot.modelCatalogs[.codex] ?? []).isEmpty }
        let catalog = await store.snapshot.modelCatalogs[.codex] ?? []
        note("codex catalog (\(catalog.count)): " + catalog.map { "\($0.value) [\($0.effortLevels?.joined(separator: "/") ?? "-")]" }.joined(separator: ", "))
        check(probed, "the startup probe recorded Codex's catalog")
        check(await store.snapshot.modelCatalogs[.claude] == nil, "no Claude catalog was recorded (no claude binary)")
        // Codex's own list with the hidden models, read directly: none of them is in the daemon's catalog.
        let configuration = ProcessConfiguration(
            executable: URL(fileURLWithPath: RealCodexTests.binary), arguments: ["app-server", "--listen", "stdio://"],
            environment: environment, currentDirectory: paths.root
        )
        let hidden = await CodexAppServer.run(configuration, timeout: .seconds(30), registry: registry) { server -> [String]? in
            guard let page = await server.request(CodexWire.modelList, params: ["includeHidden": .bool(true)]) else { return nil }
            return (page["data"]?.arrayValue ?? []).filter { $0["hidden"]?.boolValue == true }.compactMap { $0["id"]?.stringValue }
        }
        note("hidden models Codex lists with includeHidden: \(hidden.map { $0.isEmpty ? "none" : $0.joined(separator: ", ") } ?? "couldn't read")")
        if let hidden { check(!catalog.contains { hidden.contains($0.value) }, "no hidden model is in the catalog") }
        let (client, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        await client.close()
        check(welcome.snapshot.modelCatalogs[.codex]?.map(\.value) == catalog.map(\.value), "a client's Welcome carries the same Codex catalog")
        // The cheapest-looking model at its lowest effort, for every turn after this.
        let pick = catalog.first { $0.value.contains("mini") } ?? catalog.first
        let effort = pick?.effortLevels?.contains("low") == true ? "low" : pick?.effortLevels?.first
        state.withLock { $0.model = pick?.value; $0.effort = effort }
        note("turns use model \(pick?.value ?? "Codex's default"), effort \(effort ?? "default")")
    }

    func realTurn() async throws {
        let daemon = try current
        let project = try await daemon.manager.addProject(path: repo.path)
        let session = try await daemon.manager.createSession(SessionCreateParams(
            projectID: project.id, name: "real-codex", workspace: .root, provider: .codex
        )).session
        state.withLock { $0.session = session }
        check(session.agents[0].provider == .codex, "the session's agent is a Codex agent")
        let (model, effort) = state.withLock { ($0.model, $0.effort) }
        try await setSettings(AgentSettings(model: model, effort: effort))
        let defaultMode = try await agent()?.effective?.permissionMode
        note("default permission mode (effective before any turn): \(defaultMode ?? "nil")")

        let outcome = try await turn("Remember the code word ZEBRA-42 for later. For now reply with exactly: pong")
        check(outcome.reply.lowercased().contains("pong"), "the reply contains pong")
        check(outcome.result?.subtype == "success" && outcome.result?.isError == false, "the turn's result is a success (\(outcome.result.map { "\($0.subtype) \($0.isError)" } ?? "none"))")
        check(Self.userTexts(outcome.items).first?.contains("ZEBRA-42") == true, "the prompt is the turn's user row")
        let agent = try await agent()
        let thread = agent?.conversationID
        note("thread \(thread ?? "nil"), previous \(agent?.previousConversationIDs ?? []), lastExit \(String(describing: agent?.lastExit))")
        note("context \(String(describing: agent?.context)), effective \(String(describing: agent?.effective))")
        note("usage in the snapshot: \(String(describing: await daemon.manager.store.snapshot.usage))")
        check(thread.map(CodexProvider.isValidConversationID) == true, "Codex's thread id is stored as the conversation id")
        check(agent?.previousConversationIDs.isEmpty == true, "no previous conversation ids")
        check(agent?.lastExit == nil, "no lastExit")
        check(agent?.effective?.permissionMode == "auto", "the default mode is auto")
        check(agent?.context != nil, "a context usage was reported")
        state.withLock { $0.thread = thread }
        // Re-choosing the session's own (System) pin after the turn is a no-op: the thread stays (#140).
        let repinned = try await daemon.manager.setSessionAccount(SetAccountParams(sessionID: session.id, accountID: Account.defaultID))
        check(repinned.agents[0].conversationID == thread, "re-choosing the session's own account keeps the thread")
        check(!outcome.items.contains { if case .unrecognized = $0 { true } else { false } }, "no unrecognized rows")
    }

    func toolTurn() async throws {
        let (model, effort) = state.withLock { ($0.model, $0.effort) }
        // a. auto (workspace-write sandbox, on-request approvals).
        let echo = try await turn("Run the shell command `echo hello` and then reply with exactly the command's output.")
        let uses = Self.toolUses(echo.items)
        note("auto: approvals requested \(echo.approvals.map { "\($0.toolName): \(Self.excerpt($0.description ?? "-", 80)) input \(Self.excerpt(String(describing: $0.input), 120))" })")
        note("auto: tool rows \(uses.map { "\($0.name) \(Self.excerpt(String(describing: $0.input), 120))" })")
        for use in uses { note("  result \(use.id): \(echo.toolResults[use.id].map { "\($0.isError ? "error" : "ok") \(Self.excerpt($0.content, 120))" } ?? "none")") }
        check(!uses.isEmpty, "the command shows as a tool row")
        check(uses.allSatisfy { echo.toolResults[$0.id] != nil }, "every tool row has its result")
        check(uses.contains { echo.toolResults[$0.id]?.content.contains("hello") == true }, "a tool result holds hello")
        check(echo.reply.lowercased().contains("hello"), "the reply says hello")
        note("on-request in auto mode: \(echo.approvals.isEmpty ? "the command ran with no approval request (sandboxed)" : "asked \(echo.approvals.count) time(s)")")

        // b/c. read-only: a write needs an approval; allow it, then deny another.
        try await setSettings(AgentSettings(model: model, effort: effort, permissionMode: "read-only"))
        let approved = repo.appending(path: "approved.txt"), declined = repo.appending(path: "declined.txt")
        let allow = try await turn("Run the shell command `touch approved.txt`, then reply in one short sentence.", approvals: .allow)
        note("read-only allow: approvals \(allow.approvals.map { "\($0.id) \($0.toolName) \(Self.excerpt($0.description ?? "-", 80))" })")
        for use in Self.toolUses(allow.items) { note("  \(use.name) result: \(allow.toolResults[use.id].map { "\($0.isError ? "error" : "ok") \(Self.excerpt($0.content, 120))" } ?? "none")") }
        // The person's `approvals_reviewer = "auto_review"` (Codex config) sends approvals to Codex's own reviewer instead.
        let reviewed = Self.autoReviewed(allow.items)
        if reviewed { note("Codex's auto-reviewer decided the approval (item/autoApprovalReview/*): Percolator never saw it") }
        check(!allow.approvals.isEmpty, "read-only: an approval was requested for the write\(reviewed ? " (auto_review answered it instead)" : "")")
        check(FileManager.default.fileExists(atPath: approved.path), "allowed: approved.txt exists")
        check(Self.toolUses(allow.items).allSatisfy { allow.toolResults[$0.id] != nil }, "allowed: every tool row completed")
        check(try await conversation().pendingRequests.isEmpty, "allowed: no request left pending")

        let deny = try await turn("Run the shell command `touch declined.txt`, then reply in one short sentence.", approvals: .deny)
        note("read-only deny: approvals \(deny.approvals.map { "\($0.id) \($0.toolName)" })")
        for use in Self.toolUses(deny.items) { note("  \(use.name) result: \(deny.toolResults[use.id].map { "\($0.isError ? "error" : "ok") \(Self.excerpt($0.content, 120))" } ?? "none")") }
        check(!deny.approvals.isEmpty, "read-only: an approval was requested for the second write\(Self.autoReviewed(deny.items) ? " (auto_review answered it instead)" : "")")
        check(!FileManager.default.fileExists(atPath: declined.path), "denied: declined.txt doesn't exist")
        check(Self.toolUses(deny.items).allSatisfy { deny.toolResults[$0.id] != nil }, "denied: every tool row is closed")
        check(deny.result != nil, "denied: the turn still ended (\(deny.result?.subtype ?? "none"))")
        try await setSettings(AgentSettings(model: model, effort: effort, permissionMode: "auto"))
    }

    func interrupt() async throws {
        let daemon = try current
        let agentID = try agentID()
        let before = try await conversation().items.count
        try await daemon.manager.prompt(AgentPromptParams(
            agentID: agentID, text: "Use the shell to run exactly this one command: `for i in $(seq 1 200); do echo $i; sleep 1; done`. Then reply done."
        ))
        // Until the loop's row is open (an approval, should one come, is allowed).
        let open = await eventually(timeout: .seconds(120)) {
            let conversation = await daemon.agents.conversation(of: agentID)
            for request in conversation.pendingRequests { try? await daemon.agents.respond(to: request.id, from: agentID, with: .allow) }
            return Run.toolUses(conversation.items.dropFirst(before)).contains { conversation.toolResults[$0.id] == nil }
        }
        guard open else {
            note("rows \(Self.kinds(try await conversation().items.dropFirst(before)))")
            throw NotDriven(reason: "no open command row within 120 s")
        }
        try await daemon.agents.interrupt(agentID)
        let settled = await eventually(timeout: .seconds(60)) {
            let new = await daemon.agents.conversation(of: agentID).items.dropFirst(before)
            guard !Run.results(new).isEmpty else { return false }
            return await !daemon.agents.isInTurn(agentID)
        }
        let conversation = try await conversation()
        let new = Array(conversation.items.dropFirst(before))
        note("rows \(Self.kinds(new))")
        for use in Self.toolUses(new) { note("  \(use.name) result: \(conversation.toolResults[use.id].map { "\($0.isError ? "error" : "ok") \(Self.excerpt($0.content, 100))" } ?? "none")") }
        check(settled, "the turn ended after the interrupt")
        check(Self.results(new).last?.subtype == "interrupted", "the result is interrupted (\(Self.results(new).last?.subtype ?? "none"))")
        check(Self.toolUses(new).allSatisfy { conversation.toolResults[$0.id] != nil }, "no tool row is left open")
        check(try await agent()?.lastExit == nil, "an interrupt is not a crash (no lastExit)")
        check(await daemon.agents.isProcessRunning(agentID), "the app-server stays for the next turn")
        let next = try await turn("Reply with exactly: still here")
        check(next.reply.lowercased().contains("still here"), "the agent answers the next prompt")
        check(next.result?.subtype == "success", "the next turn succeeds")
    }

    func resume() async throws {
        let daemon = try current
        let agentID = try agentID()
        let thread = state.withLock { $0.thread }
        await daemon.agents.stop([agentID])
        check(await eventually(timeout: .seconds(30)) { await !daemon.agents.isProcessRunning(agentID) }, "the runner's process is gone")
        let outcome = try await turn("What was the code word I asked you to remember at the start? Reply with just the code word.")
        let agent = try await agent()
        note("thread \(agent?.conversationID ?? "nil"), previous \(agent?.previousConversationIDs ?? [])")
        check(agent?.conversationID == thread, "the same thread was resumed")
        check(agent?.previousConversationIDs.isEmpty == true, "no previous conversation ids")
        check(outcome.reply.uppercased().contains("ZEBRA-42"), "Codex remembers the code word from the first turn")
        check(outcome.result?.subtype == "success", "the resumed turn succeeds")
    }

    func writerConflict() async throws {
        let daemon = try current
        let agentID = try agentID()
        guard let thread = state.withLock({ $0.thread }) else { throw NotDriven(reason: "no thread") }
        await daemon.agents.stop([agentID])
        _ = await eventually(timeout: .seconds(30)) { await !daemon.agents.isProcessRunning(agentID) }
        let configuration = ProcessConfiguration(
            executable: URL(fileURLWithPath: RealCodexTests.binary), arguments: ["app-server", "--listen", "stdio://"],
            environment: environment, currentDirectory: repo
        )
        guard let holder = await CodexAppServer.open(configuration, timeout: .seconds(30), registry: registry) else {
            throw NotDriven(reason: "couldn't start a second codex app-server")
        }
        let listParams: [String: JSONValue] = [
            "cwd": .array([.string(repo.path)]), "limit": .number(50), "sortKey": .string("created_at"), "sortDirection": .string("desc"),
        ]
        let threadsBefore = await holder.request(CodexWire.threadList, params: listParams)?["data"]?.arrayValue?.compactMap { $0["id"]?.stringValue }
        let held = await holder.send(CodexWire.threadResume, params: ["threadId": .string(thread), "excludeTurns": .bool(true)])
        switch held {
        case .success: note("the holder resumed the thread (it is now its writer)")
        case .failure(let failure): note("the holder couldn't resume: \(String(describing: failure))")
        }
        guard case .success = held else {
            await holder.close()
            throw NotDriven(reason: "the second app-server couldn't take the thread")
        }
        let text = "Reply with exactly: conflict-check"
        do {
            try await daemon.manager.prompt(AgentPromptParams(agentID: agentID, text: text))
            check(false, "the prompt is refused while another process writes the thread")
            _ = await eventually(timeout: RealCodexTests.turnTimeout) { await !daemon.agents.isInTurn(agentID) }
        } catch let error as ProtocolError {
            note("refused: \(error.code) \(error.message)")
            state.withLock { $0.refusedPrompts.append(text) }
            check(error.code == .launchFailed, "the prompt fails launchFailed")
            check(error.message.contains("active writer"), "the message names the other writer")
        }
        let agent = try await agent()
        note("after: thread \(agent?.conversationID ?? "nil"), previous \(agent?.previousConversationIDs ?? []), lastExit \(String(describing: agent?.lastExit))")
        check(agent?.conversationID == thread, "the thread is unchanged")
        check(agent?.previousConversationIDs.isEmpty == true, "no new thread replaced it")
        let threadsAfter = await holder.request(CodexWire.threadList, params: listParams)?["data"]?.arrayValue?.compactMap { $0["id"]?.stringValue }
        note("threads in the workspace before \(threadsBefore ?? []) after \(threadsAfter ?? [])")
        if let threadsBefore, let threadsAfter { check(Set(threadsAfter) == Set(threadsBefore), "Codex has no new thread in the workspace (not forked)") }
        await holder.close()
        check(await eventually(timeout: .seconds(10)) { holder.hasExited }, "the holder is gone")

        let resumed = try await turn("Reply with exactly: resumed")
        check(resumed.result?.subtype == "success", "once the other writer is gone the prompt resumes the thread")
        check(try await self.agent()?.conversationID == thread, "still the same thread")
    }

    func handoff() async throws {
        let daemon = try current
        let agentID = try agentID()
        guard let thread = state.withLock({ $0.thread }) else { throw NotDriven(reason: "no thread") }
        let before = try await conversation()
        let info = try await daemon.manager.openAgentInTerminal(OpenInTerminalParams(agentID: agentID, interrupt: false, cols: 120, rows: 40))
        note("TUI terminal \(info.id): \(info.command ?? "nil") in \(info.cwd), state \(info.state)")
        check(info.command?.contains("resume") == true && info.command?.contains(thread) == true, "the terminal runs codex resume of the thread")
        check(try await self.agent()?.mode == .terminal, "the agent is in terminal mode")
        // While the TUI holds the thread, a rendered prompt is refused before anything starts.
        do {
            try await daemon.manager.prompt(AgentPromptParams(agentID: agentID, text: "rendered during the hand-off"))
            check(false, "a rendered prompt is refused during the hand-off")
        } catch let error as ProtocolError {
            check(error.code == .inTerminal, "a rendered prompt is refused inTerminal (\(error.code))")
        }

        let terminals = daemon.terminals
        @Sendable func screen() async -> String {
            guard let attachment = try? await terminals.attach(info.id) else { return "" }
            attachment.detach()
            return Run.plain(attachment.replay)
        }
        // Ready: output arrived and stopped changing for 2 s.
        let lastLength = Mutex((length: -1, since: ContinuousClock.now))
        let ready = await eventually(timeout: .seconds(60)) {
            let length = await screen().count
            return lastLength.withLock { last in
                if length != last.length { last = (length, ContinuousClock.now); return false }
                return length > 0 && ContinuousClock.now - last.since > .seconds(2)
            }
        }
        note("TUI screen after start (tail): \(Self.excerpt(String(await screen().suffix(600)), 600))")
        // Never type into a menu the TUI put up (Return there picks its first entry: Codex's update prompt's is "Update
        // now", which runs `brew upgrade --cask codex`). Anything but the plain composer: hand back and stop.
        let blocker = CodexTUIGuard.blocker(in: await screen())
        guard ready, blocker == nil else {
            _ = try await daemon.manager.returnAgentToRendered(AgentTarget(agentID: agentID))
            throw NotDriven(reason: ready ? "the TUI showed a menu (\(blocker ?? "")); nothing typed into it" : "the TUI never settled")
        }
        let prompt = "Reply with exactly: ping"
        check(await terminals.write(Data(prompt.utf8), to: info.id), "typed the prompt into the TUI")
        let echoed = await eventually(timeout: .seconds(15)) { await screen().contains(prompt) }
        guard check(echoed, "the TUI shows the typed prompt") else {
            _ = try await daemon.manager.returnAgentToRendered(AgentTarget(agentID: agentID))
            throw NotDriven(reason: "the typed prompt never showed in the TUI's composer; Return not pressed")
        }
        // Once more right before Return: a menu that came up late (a background update check) must never get it.
        if let late = CodexTUIGuard.blocker(in: await screen()) {
            _ = try await daemon.manager.returnAgentToRendered(AgentTarget(agentID: agentID))
            throw NotDriven(reason: "the TUI showed a menu (\(late)) after the prompt was typed; Return not pressed")
        }
        check(await terminals.write(Data("\r".utf8), to: info.id), "pressed Return")
        state.withLock { $0.handoffPrompts.append(prompt) }
        let mirroredPrompt = await eventually(timeout: .seconds(120)) {
            Run.userTexts(await daemon.agents.conversation(of: agentID).items.dropFirst(before.items.count)).contains { $0.contains("ping") }
        }
        let mirroredReply = await eventually(timeout: .seconds(120)) {
            Run.assistantTexts(await daemon.agents.conversation(of: agentID).items.dropFirst(before.items.count)).contains { $0.lowercased().contains("ping") }
        }
        let during = try await conversation()
        note("mirrored rows \(Self.kinds(during.items.dropFirst(before.items.count)))")
        note("TUI screen after the turn (tail): \(Self.excerpt(String(await screen().suffix(800)), 800))")
        check(mirroredPrompt, "the mirror published the TUI's user message")
        check(mirroredReply, "the mirror published the TUI's reply")
        check(Array(during.items.prefix(before.items.count)) == before.items, "the history the conversation had isn't repeated or changed")

        let returned = try await daemon.manager.returnAgentToRendered(AgentTarget(agentID: agentID))
        note("returned: mode \(returned.agents[0].mode), thread \(returned.agents[0].conversationID ?? "nil"), previous \(returned.agents[0].previousConversationIDs), terminals \(returned.terminals.count)")
        check(returned.agents[0].mode == .rendered, "the agent is rendered again")
        check(returned.agents[0].conversationID == thread, "the thread is unchanged (none adopted)")
        check(returned.terminals.isEmpty, "the TUI's terminal is gone")
        let back = try await turn("Reply with exactly: back")
        check(back.result?.subtype == "success", "a rendered prompt after the hand-off resumes the thread (no active-writer error)")
        check(back.reply.lowercased().contains("back"), "the reply says back")
        check(try await self.agent()?.conversationID == thread, "still the same thread")
    }

    func rebuild() async throws {
        let first = try current
        let agentID = try agentID()
        let thread = state.withLock { $0.thread }
        let live = await first.agents.conversation(of: agentID)
        await first.stop()
        daemon.withLock { $0 = nil }
        let second = try await startDaemon()
        let started = ContinuousClock.now
        let (snapshot, _) = try await second.agents.subscribe(agentID)
        let rebuilt = snapshot.conversation
        note("rebuilt in \(ContinuousClock.now - started): \(rebuilt.items.count) rows (live had \(live.items.count))")
        let refused = state.withLock { $0.refusedPrompts }
        let liveUser = Self.userTexts(live.items).filter { !refused.contains($0) }
        let rebuiltUser = Self.userTexts(rebuilt.items)
        note("live prompts \(liveUser.map { Self.excerpt($0, 40) })")
        note("rebuilt prompts \(rebuiltUser.map { Self.excerpt($0, 40) })")
        check(rebuiltUser == liveUser, "the rebuilt prompts are the live ones, in order")
        let liveReplies = Self.assistantTexts(live.items), rebuiltReplies = Self.assistantTexts(rebuilt.items)
        note("live replies \(liveReplies.map { Self.excerpt($0, 40) })")
        note("rebuilt replies \(rebuiltReplies.map { Self.excerpt($0, 40) })")
        check(rebuiltReplies == liveReplies, "the rebuilt replies are the live ones, in order")
        // Known divergence (Codex 0.166.0, observed): a command the person declined never ran and Codex keeps no item for
        // it (`thread/items/list` has only the turn's messages), so a rebuild can't show its row. Left out, and noted.
        let declined = Set(Self.toolUses(live.items).filter { use in
            live.toolResults[use.id].map { $0.isError && $0.content == "Declined" } == true
        }.map(\.id))
        let liveTools = Self.toolUses(live.items).map(\.id).filter { !declined.contains($0) }
        let rebuiltTools = Self.toolUses(rebuilt.items).map(\.id)
        let declinedRebuilt = rebuiltTools.filter(declined.contains)
        note("declined tool rows live \(declined.count), of them in the rebuild \(declinedRebuilt.count) (Codex keeps no item for a declined command)")
        check(rebuiltTools.filter { !declined.contains($0) } == liveTools, "the rebuilt tool rows are the live ones, declined ones aside (\(rebuiltTools.count) vs \(liveTools.count))")
        check(rebuiltTools.allSatisfy { rebuilt.toolResults[$0] != nil }, "every rebuilt tool row has a result")
        let liveResults = Self.results(live.items).map(\.subtype), rebuiltResults = Self.results(rebuilt.items).map(\.subtype)
        note("live results \(liveResults), rebuilt results \(rebuiltResults)")
        let handoffTurns = state.withLock { $0.handoffPrompts.count }
        check(rebuiltResults.count == liveResults.count + handoffTurns, "one result per turn (the live ones, plus each hand-off turn's)")
        // Turn by turn. Known, expected differences: a hand-off turn has a result only once rebuilt (the mirror publishes
        // none), and live-only rows (Codex notifications Percolator doesn't map, process exits) aren't history.
        let handoff = state.withLock { $0.handoffPrompts }
        let liveKept = live.items.filter { item in
            guard case .assistant(let message) = item, !message.blocks.isEmpty else { return true }
            return !message.blocks.allSatisfy { if case .toolUse(let use) = $0 { declined.contains(use.id) } else { false } }
        }
        let liveTurns = Self.turns(liveKept, dropping: ["processExit", "unrecognized"])
        let rebuiltTurns = Self.turns(rebuilt.items, dropping: []).map { turn -> (prompt: String, kinds: [String]) in
            handoff.contains(turn.prompt) ? (turn.prompt, turn.kinds.filter { !$0.hasPrefix("result:") }) : turn
        }
        let liveOnly = Self.kinds(live.items).filter { $0 == "unrecognized" || $0 == "processExit" }.count
        note("live-only rows left out of the comparison: \(liveOnly); hand-off turns compared without their result: \(handoff.count)")
        let liveMatched = liveTurns.filter { !refused.contains($0.prompt) }
        for (index, pair) in zip(liveMatched, rebuiltTurns).enumerated() where pair.0.kinds != pair.1.kinds || pair.0.prompt != pair.1.prompt {
            note("turn \(index) differs: live \(pair.0.kinds) rebuilt \(pair.1.kinds)")
        }
        check(liveMatched.map(\.kinds) == rebuiltTurns.map(\.kinds), "each rebuilt turn's rows are the live turn's, in order")

        // The readers took no writer: the next prompt resumes the thread on the restarted daemon.
        let after = try await turn("Reply with exactly: after-restart")
        let agent = try await agent()
        check(after.result?.subtype == "success", "a prompt after the restart succeeds")
        check(agent?.conversationID == thread, "the same thread after the restart")
        check(agent?.previousConversationIDs.isEmpty == true, "no previous conversation ids")
    }

    /// Whether Codex's own approval reviewer (`approvals_reviewer = "auto_review"`) decided something in `items` (its
    /// notifications reach the conversation as unrecognized rows).
    static func autoReviewed(_ items: [ConversationItem]) -> Bool {
        items.contains { if case .unrecognized(let payload) = $0 { String(describing: payload).contains("autoApprovalReview") } else { false } }
    }

    /// `items` cut into turns at each top-level prompt (rows before the first prompt are left out), `dropping` row kinds.
    static func turns(_ items: [ConversationItem], dropping: Set<String>) -> [(prompt: String, kinds: [String])] {
        var turns: [(prompt: String, kinds: [String])] = []
        for item in items {
            let kind = kinds([item])[0]
            if case .user(let message) = item, message.parentToolUseID == nil {
                turns.append((message.text, [kind]))
            } else if !dropping.contains(kind), !turns.isEmpty {
                turns[turns.count - 1].kinds.append(kind)
            }
        }
        return turns
    }

    /// The bytes a TUI wrote, without escape sequences.
    static func plain(_ data: Data) -> String {
        let text = String(decoding: data, as: UTF8.self)
        let patterns = [#"\x{1B}\][^\x{07}\x{1B}]*(\x{07}|\x{1B}\\)"#, #"\x{1B}\[[0-9;?<>=!]*[ -/]*[@-~]"#, #"\x{1B}[@-Z\\-_]"#]
        return patterns.reduce(text) { $0.replacingOccurrences(of: $1, with: " ", options: .regularExpression) }
    }
}
