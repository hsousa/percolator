import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSessionTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")

    static func snapshot(seq: UInt64, items: [ConversationItem] = []) -> ConversationSnapshot {
        ConversationSnapshot(agentID: agent, conversation: Conversation(items: items), seq: seq)
    }
    static func event(_ seq: UInt64, _ event: AgentEvent) -> AgentStreamEvent {
        AgentStreamEvent(agentID: agent, seq: seq, event: event)
    }
    static func user(_ id: String, _ text: String) -> AgentEvent { .userMessage(UserMessage(id: id, text: text, parentToolUseID: nil)) }
    static func delta(_ text: String) -> AgentEvent { .blockDelta(BlockDelta(messageID: "m", index: 0, kind: .text, text: text)) }

    func makeSession(_ source: FakeAgentSource, flush: Duration = .zero) -> AgentSession {
        AgentSession(agent: Self.agent, source: { source }, flushInterval: flush, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)))
    }

    @Test(.timeLimit(.minutes(1)))
    func appliesTheSnapshotThenFoldsLaterEvents() async {
        let source = FakeAgentSource()
        let (stream, feed) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1, items: [.user(UserMessage(id: "u0", text: "hi", parentToolUseID: nil))]), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(session.conversation.items.count == 1)
        feed.yield(Self.event(2, Self.user("u1", "again")))
        await waitUntil { session.conversation.items.count == 2 }
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func resubscribesFromAFreshSnapshotWhenTheStreamEnds() async {
        let source = FakeAgentSource()
        let (first, firstFeed) = FakeAgentSource.makeStream()
        let (second, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1), first))
        source.enqueue(.stream(Self.snapshot(seq: 9, items: [.user(UserMessage(id: "u", text: "later", parentToolUseID: nil))]), second))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        firstFeed.finish()
        await waitUntil { session.conversation.items.count == 1 && session.phase == .live }
        #expect(source.follows == 2)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func retriesAfterAFailedSubscribe() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.failure(ClientError.connectionClosed))
        source.enqueue(.stream(Self.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(source.follows == 2)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func sendReportsFailureWithoutClearingTheConversation() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(await session.send("go") == true)
        #expect(source.recorded.prompts == ["go"])
        source.failSends(with: ProtocolError(code: .notFound, message: "No such agent"))
        #expect(await session.send("again") == false)
        #expect(session.failure != nil)
        await session.stop()
    }

    /// A new session's first prompt shows from before the stream is live until the conversation shows a prompt; then it
    /// is gone from the store too, so a later empty conversation (a /clear) never shows it again.
    @Test(.timeLimit(.minutes(1)))
    func aNewSessionsFirstPromptShowsUntilTheConversationHasItems() async throws {
        let source = FakeAgentSource()
        let (stream, events) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1), stream))
        let starting = StartingPrompts()
        let first = try #require(StartingPrompts.message(text: "go", attachments: nil))
        starting.set(first, for: Self.agent)
        let session = AgentSession(
            agent: Self.agent, source: { source }, flushInterval: .zero, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)),
            startingPrompts: starting)
        #expect(session.sending == first, "shown before the stream is live")
        session.start()
        await waitUntil { session.phase == .live }
        #expect(session.sending == first, "an empty snapshot keeps it")
        events.yield(Self.event(2, .notice(AgentNotice(level: .info, text: "warming up", sentAt: nil))))
        await waitUntil { session.hasItems }
        #expect(session.sending == first, "an item that isn't the prompt keeps it")
        events.yield(Self.event(3, Self.user("u", "go")))
        await waitUntil { session.sending == nil }
        #expect(starting.prompt(for: Self.agent) == nil)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aSentPromptIsHeldUntilTheConversationShowsIt() async {
        let source = FakeAgentSource()
        let (stream, events) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(await session.send("go"))
        #expect(session.sending?.text == "go", "answered, not echoed yet")
        events.yield(AgentStreamEvent(
            agentID: Self.agent, seq: 2,
            event: .userMessage(UserMessage(id: "u", text: "go", parentToolUseID: nil))))
        await waitUntil { session.sending == nil }
        source.failSends(with: ProtocolError(code: .notFound, message: "No such agent"))
        #expect(await session.send("again") == false)
        #expect(session.sending == nil)
        await session.stop()
    }

    static func request(_ id: String) -> AgentEvent {
        .permissionRequested(PermissionRequest(id: id, toolName: "Bash", toolUseID: nil, input: .null, description: nil, questions: nil))
    }

    @Test(.timeLimit(.minutes(1)))
    func interruptRecordsAndReportsFailure() async {
        let source = FakeAgentSource()
        let session = makeSession(source)
        await session.interrupt()
        #expect(source.recorded.interrupts == 1)
        #expect(session.failure == nil)
        source.failSends(with: ProtocolError(code: .invalidRequest, message: "No turn running"))
        await session.interrupt()
        #expect(session.failure == "No turn running")
    }

    @Test(.timeLimit(.minutes(1)))
    func intentsWithoutAConnectionFail() async {
        let session = AgentSession(agent: Self.agent, source: { nil })
        #expect(await session.send("go") == false)
        #expect(session.failure != nil)
        #expect(await session.respond(to: "r", decision: .allow) == false)
        #expect(session.failure != nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondRespondWhileOneIsInFlightIsDropped() async {
        let source = FakeAgentSource()
        let session = makeSession(source)
        source.holdResponds(true)
        let first = Task { await session.respond(to: "r", decision: .allow) }
        await waitUntil { session.respondingTo.contains("r") }
        #expect(await session.respond(to: "r", decision: .allow) == false)
        source.holdResponds(false)
        #expect(await first.value == true)
        #expect(source.recorded.responses == ["r"])
        #expect(session.respondingTo.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func respondingToAnAlreadyAnsweredRequestIsNotAFailure() async {
        let source = FakeAgentSource()
        let session = makeSession(source)
        source.failResponds(with: ProtocolError(code: .notFound, message: "No such request"))
        #expect(await session.respond(to: "r", decision: .allow) == false)
        #expect(session.failure == nil)
        source.failResponds(with: ProtocolError(code: .internalError, message: "boom"))
        #expect(await session.respond(to: "r", decision: .allow) == false)
        #expect(session.failure == "boom")
    }

    /// #561: an answer refused because this connection isn't verified as the person says so and how to fix it, not the
    /// daemon's generic sentence.
    @Test(.timeLimit(.minutes(1)))
    func aPersonRequiredRefusalExplainsTheUnverifiedWindow() async {
        let source = FakeAgentSource()
        let session = makeSession(source)
        source.failResponds(with: ProtocolError(code: .personRequired, message: "Only the person can answer this, in Percolator"))
        #expect(await session.respond(to: "r", decision: .allow) == false)
        #expect(session.failure == PersonVerification.refusal)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnknownAgentStopsResubscribing() async {
        let source = FakeAgentSource()
        source.enqueue(.failure(ProtocolError(code: .notFound, message: "No such agent")))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .unavailable }
        #expect(session.failure == "No such agent")
        try? await Task.sleep(for: .milliseconds(20))
        #expect(source.follows == 1)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopUnsubscribes() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        await session.stop()
        #expect(source.recorded.calls == ["follow", "unsubscribe"])
    }

    @Test func activityComesFromTheAgentsOwnTurn() {
        let exit = AgentExit(reason: .daemonRestart, message: nil, at: .distantPast)
        func session(_ turn: AgentTurnState?, status: SessionStatus = .idle) -> Session {
            Session(
                id: SessionID(host: HostID(rawValue: "t"), local: "s"), projectID: ProjectID(host: HostID(rawValue: "t"), local: "p"),
                name: "s", workspace: .root, status: status,
                agents: [Agent(id: Self.agent, conversationID: "c", previousConversationIDs: [], lastExit: exit, turn: turn)],
                createdAt: .distantPast, lastActivityAt: .distantPast
            )
        }
        #expect(AgentActivity(agent: Self.agent, in: session(.running)).isTurnActive)
        #expect(AgentActivity(agent: Self.agent, in: session(.waiting)).isTurnActive)
        #expect(AgentActivity(agent: Self.agent, in: session(nil)) == AgentActivity(isTurnActive: false, lastExit: exit))
        #expect(AgentActivity(agent: Self.agent, in: session(nil, status: .stopped)).lastExit == exit)
        #expect(!AgentActivity(agent: Self.agent, in: session(nil, status: .running)).isTurnActive, "a sibling works")
        #expect(AgentActivity(agent: AgentID(host: HostID(rawValue: "t"), local: "other"), in: session(.running)) == AgentActivity())
        #expect(AgentActivity(agent: Self.agent, in: session(nil)).limit == nil)
        var limited = session(nil)
        let limit = AgentLimit(kind: .weekly, resetsAt: Date(timeIntervalSince1970: 5))
        limited.agents[0].limit = limit
        #expect(AgentActivity(agent: Self.agent, in: limited).limit == limit)
        #expect(AgentActivity(agent: Self.agent, in: limited).isTurnActive == false)
        #expect(AgentActivity(agent: Self.agent, in: nil) == AgentActivity())
    }

    @Test func conversationHelpersIgnoreUnrecognizedOutput() {
        var conversation = Conversation()
        #expect(conversation.lastRecognizedItem == nil)
        conversation.apply(Self.user("u", "hi"))
        conversation.apply(.unrecognized(.string("?")))
        #expect(conversation.lastRecognizedItem?.offset == 0)
        #expect(conversation.lastPrompt == "hi")
        conversation.apply(Self.request("r"))
        #expect(conversation.isWaiting)
    }

    /// Retry re-sends the last prompt with its attachments (#130); a prompt that starts with its token still counts (only
    /// a bracketed message without attachments is a synthetic one, like "[Request interrupted by user]").
    @Test func theLastPromptKeepsItsAttachments() throws {
        let id = AttachmentID(hashing: Data([1]))
        let attached = [PromptAttachment(number: 1, id: id)]
        var conversation = Conversation()
        conversation.apply(.userMessage(UserMessage(id: "u1", text: "[Image #1] what is this", parentToolUseID: nil, attachments: attached)))
        conversation.apply(.userMessage(UserMessage(id: "u2", text: "[Request interrupted by user]", parentToolUseID: nil)))
        let last = try #require(conversation.lastPromptMessage)
        #expect(last.text == "[Image #1] what is this")
        #expect(last.attachments == attached)
        #expect(conversation.lastPrompt == "[Image #1] what is this")
    }

    /// The composer's ↑/↓ history (#613): top-level prompts newest first, slash commands kept, synthetic lines and
    /// subagent prompts left out, a repeat of the one before it collapsed (not one further back).
    @Test func promptHistoryIsTheTopLevelPromptsNewestFirst() {
        let id = AttachmentID(hashing: Data([1]))
        var conversation = Conversation()
        #expect(conversation.promptHistory.isEmpty)
        conversation.apply(Self.user("u1", "first"))
        conversation.apply(.userMessage(UserMessage(id: "u2", text: "inner", parentToolUseID: "tool")))
        conversation.apply(Self.user("u3", "/review"))
        conversation.apply(Self.user("u4", "/review"))
        conversation.apply(.userMessage(UserMessage(id: "u5", text: "[Request interrupted by user]", parentToolUseID: nil)))
        conversation.apply(.userMessage(UserMessage(
            id: "u6", text: "[Image #1] look", parentToolUseID: nil, attachments: [PromptAttachment(number: 1, id: id)])))
        conversation.apply(.userMessage(UserMessage(
            id: "u7", text: "[Image #2]", parentToolUseID: nil, attachments: [PromptAttachment(number: 2, id: id)])))
        conversation.apply(Self.user("u8", "first"))
        conversation.apply(Self.user("u9", "[bug] login fails"))
        conversation.apply(.userMessage(UserMessage(
            id: "u10", text: "compare [Image #1] with [Image #2]\n[File #3]\nplease", parentToolUseID: nil,
            attachments: [PromptAttachment(number: 1, id: id)])))
        // Text only: a sent prompt's attachment tokens are dropped with the space before them (no chip without its
        // attachment; a line left empty goes), and a prompt that was only attachments has no entry. A typed prompt
        // starting with "[" is a prompt; only the interrupt marker isn't.
        #expect(conversation.promptHistory == ["compare with\nplease", "[bug] login fails", "first", "look", "/review", "first"])
    }

    /// #1644: the prompt made from page notes holds the page's text; only the person's words leave it.
    @Test func aNotesMessageNeverPutsPageTextInAComposer() {
        var conversation = Conversation()
        conversation.apply(Self.user("u1", "typed"))
        let notes = PromptNotes(message: "fix", notes: [PromptNote(id: "n", text: "red", target: .unknown("x"))])
        conversation.apply(.userMessage(UserMessage(id: "u2", text: "BEGIN PAGE TEXT hostile", parentToolUseID: nil, notes: notes)))
        // #1645: the message above the notes is typed; the notes and the prompt made of them aren't.
        #expect(conversation.promptHistory == ["fix", "typed"])
        #expect(conversation.lastPrompt == "fix\nred")
        conversation.apply(.userMessage(UserMessage(
            id: "u3", text: "BEGIN PAGE TEXT hostile", parentToolUseID: nil, notes: PromptNotes(notes: notes.notes))))
        #expect(conversation.promptHistory == ["fix", "typed"], "no message, no entry")
    }

    @Test func conversationHelpersIgnoreNotices() {
        var conversation = Conversation()
        conversation.apply(Self.user("u", "hi"))
        conversation.apply(.notice(AgentNotice(id: "n", level: .warning, text: "Heads up")))
        conversation.apply(.unrecognized(.string("?")))
        #expect(conversation.lastRecognizedItem?.offset == 0)
        #expect(conversation.lastPrompt == "hi")
    }

    static func window(_ ids: [String], from base: Int, hasMore: Bool) -> ConversationSnapshot {
        let items = ids.map { ConversationItem.user(UserMessage(id: $0, text: $0, parentToolUseID: nil)) }
        return ConversationSnapshot(agentID: agent, conversation: Conversation(items: items, baseIndex: base), seq: 1, hasMore: hasMore)
    }
    static func page(_ ids: [String], from first: Int, hasMore: Bool) -> AgentHistoryPage {
        let items = ids.map { ConversationItem.user(UserMessage(id: $0, text: $0, parentToolUseID: nil)) }
        return AgentHistoryPage(agentID: agent, firstIndex: first, items: items, toolResults: [:], hasMore: hasMore)
    }
    static func ids(_ conversation: Conversation) -> [String] {
        conversation.items.compactMap { if case let .user(message) = $0 { message.id } else { nil } }
    }

    @Test(.timeLimit(.minutes(1)))
    func loadOlderPrependsAPageAndTracksWhetherMoreRemain() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.window(["u2", "u3"], from: 2, hasMore: true), stream))
        source.enqueuePage(Self.page(["u0", "u1"], from: 0, hasMore: false))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(session.hasMore)

        #expect(await session.loadOlder())
        #expect(Self.ids(session.conversation) == ["u0", "u1", "u2", "u3"])
        #expect(session.conversation.baseIndex == 0)
        #expect(!session.hasMore)
        #expect(!session.isLoadingOlder)
        #expect(source.recorded.historyBefores == [2])

        // Nothing more to load: no request, nothing prepended.
        #expect(await !session.loadOlder())
        #expect(source.recorded.historyBefores == [2])
        await session.stop()
    }

    /// The turn the loaded rows start inside (#1610) comes with the snapshot; each page says it anew.
    @Test(.timeLimit(.minutes(1)))
    func theCutTurnFollowsTheOldestLoadedRow() async {
        let cut = CutTurn(prompt: UserMessage(id: "u0", text: "go", parentToolUseID: nil))
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        var window = Self.window(["m2"], from: 2, hasMore: true)
        window.conversation.cutTurn = cut
        source.enqueue(.stream(window, stream))
        var inside = Self.page(["m1"], from: 1, hasMore: true)
        inside.cutTurn = cut
        source.enqueuePage(inside)
        source.enqueuePage(Self.page(["u0"], from: 0, hasMore: false))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(session.conversation.cutTurn == cut)
        #expect(await session.loadOlder())
        #expect(session.conversation.cutTurn == cut)
        #expect(await session.loadOlder())
        #expect(session.conversation.cutTurn == nil)
        await session.stop()
    }

    /// A jump (#871) asks for big pages; Load earlier leaves the size to the daemon.
    @Test(.timeLimit(.minutes(1)))
    func loadOlderPassesItsPageLimit() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.window(["u2"], from: 2, hasMore: true), stream))
        source.enqueuePage(Self.page(["u1"], from: 1, hasMore: true))
        source.enqueuePage(Self.page(["u0"], from: 0, hasMore: false))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(await session.loadOlder(limit: 1000))
        #expect(await session.loadOlder())
        #expect(source.recorded.historyLimits == [1000, nil])
        await session.stop()
    }

    /// The daemon loads a long transcript's recent part first and puts the rest at negative indices (#648): the page
    /// that reaches it is longer than the window's base (#781: it was refused, so Load earlier never got past it).
    @Test(.timeLimit(.minutes(1)))
    func loadOlderPrependsAPageReachingBelowIndexZero() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.window(["u1", "u2"], from: 1, hasMore: true), stream))
        source.enqueuePage(Self.page(["a", "b", "u0"], from: -2, hasMore: true))
        source.enqueuePage(Self.page(["z"], from: -3, hasMore: false))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }

        #expect(await session.loadOlder())
        #expect(Self.ids(session.conversation) == ["a", "b", "u0", "u1", "u2"])
        #expect(session.conversation.baseIndex == -2)
        #expect(session.hasMore)

        #expect(await session.loadOlder())
        #expect(Self.ids(session.conversation) == ["z", "a", "b", "u0", "u1", "u2"])
        #expect(session.conversation.baseIndex == -3)
        #expect(!session.hasMore)
        #expect(source.recorded.historyBefores == [1, -2])
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPageThatNoLongerJoinsTheWindowIsDropped() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.window(["u5"], from: 5, hasMore: true), stream))
        source.enqueuePage(Self.page(["u1"], from: 1, hasMore: true))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }

        #expect(await !session.loadOlder())
        #expect(Self.ids(session.conversation) == ["u5"])
        #expect(session.conversation.baseIndex == 5)
        #expect(session.hasMore)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedPageReportsTheFailureAndKeepsTheWindow() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.window(["u3"], from: 3, hasMore: true), stream))
        source.enqueuePage(failure: ProtocolError(code: .notFound, message: "gone"))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }

        #expect(await !session.loadOlder())
        #expect(session.failure == "gone")
        #expect(Self.ids(session.conversation) == ["u3"])
        #expect(session.hasMore)
        await session.stop()
    }

    /// #1704: a transcript filling its view and Tasks looking for a call ask at once: one request, one answer for both.
    @Test func aSecondLoadWaitsForThePageUnderWay() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.window(["u3"], from: 3, hasMore: true), stream))
        source.enqueuePage(Self.page(["u2"], from: 2, hasMore: true))
        source.holdHistory(true)
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        let first = Task { await session.loadOlder() }
        await waitUntil { source.recorded.historyBefores == [3] }
        let second = Task { await session.loadOlder() }
        await Task.yield()
        source.holdHistory(false)
        #expect(await first.value)
        #expect(await second.value)
        #expect(source.recorded.historyBefores == [3])
        #expect(Self.ids(session.conversation) == ["u2", "u3"])
        await session.stop()
    }

    /// The page's caller went away: whoever waits for it asks itself.
    @Test func aLoadWaitingForACancelledOneAsksItself() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.window(["u3"], from: 3, hasMore: true), stream))
        source.enqueuePage(Self.page(["u2"], from: 2, hasMore: true))
        source.holdHistory(true)
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        let first = Task { await session.loadOlder() }
        await waitUntil { source.recorded.historyBefores == [3] }
        let second = Task { await session.loadOlder() }
        await Task.yield()
        first.cancel()
        #expect(await !first.value)
        await waitUntil { source.recorded.historyBefores == [3, 3] }
        source.holdHistory(false)
        #expect(await second.value)
        #expect(Self.ids(session.conversation) == ["u2", "u3"])
        await session.stop()
    }

    /// The link went away under a page: the reconnect replaces the window, so there is nothing to tell the person.
    @Test func aPageLostWithTheLinkIsNotAFailure() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.window(["u3"], from: 3, hasMore: true), stream))
        source.enqueuePage(failure: ClientError.connectionClosed)
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(await !session.loadOlder())
        #expect(session.failure == nil && session.hasMore)
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCancelledPageLoadIsNotAFailure() async {
        let source = FakeAgentSource()
        let (stream, _) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.window(["u3"], from: 3, hasMore: true), stream))
        source.holdHistory(true)
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }

        let load = Task { await session.loadOlder() }
        await waitUntil { session.isLoadingOlder && source.recorded.historyBefores == [3] }
        load.cancel()
        #expect(await !load.value)
        #expect(session.failure == nil)
        #expect(!session.isLoadingOlder)
        #expect(Self.ids(session.conversation) == ["u3"])
        #expect(session.hasMore)
        await session.stop()
    }

    /// A typed message names the request pending at the press (#930); the app's own sends (Compact, Retry) never do.
    /// What it declined is marked denied on its tool row.
    @Test(.timeLimit(.minutes(1))) func onlyATypedMessageDeclinesThePendingRequest() async {
        let source = FakeAgentSource()
        let (stream, events) = FakeAgentSource.makeStream()
        source.enqueue(.stream(Self.snapshot(seq: 1), stream))
        let session = makeSession(source)
        session.start()
        await waitUntil { session.phase == .live }
        #expect(session.pendingRequestID == nil)
        for (seq, id) in [(UInt64(2), "r1"), (3, "r2")] {
            events.yield(Self.event(seq, .permissionRequested(
                PermissionRequest(id: id, toolName: "Bash", toolUseID: "t-\(id)", input: .null, description: nil, questions: nil))))
        }
        await waitUntil { session.pendingRequests.count == 2 }
        #expect(session.pendingRequestID == "r1")
        #expect(await session.send("/compact"))
        #expect(await session.sendTyped("queued", declining: nil))
        #expect(await session.sendTyped("gone", declining: "r0"))
        #expect(session.decisions.tools.isEmpty)
        #expect(await session.sendTyped("instead", declining: "r1"))
        #expect(source.recorded.declined == [nil, nil, "r0", "r1"])
        // #1512: a typed message goes into the running turn unless it was asked to wait; any other send says nothing.
        #expect(await session.sendTyped("after", declining: nil, delivery: .afterTurn))
        #expect(source.recorded.deliveries == [nil, .now, .now, .now, .afterTurn])
        #expect(session.decisions.tools == ["t-r1": .denied, "t-r2": .denied])
        await session.stop()
    }

    @Test(.timeLimit(.minutes(1))) func sendPassesAttachmentsAndKeepsTheRefusal() async {
        let source = FakeAgentSource()
        let session = makeSession(source)
        let attachment = PromptAttachment(number: 1, id: AttachmentID(hashing: Data([1])))
        #expect(await session.send("", attachments: [attachment]))
        #expect(source.recorded.promptAttachments == [[attachment]])
        source.failSends(with: ProtocolError(code: .attachmentNotFound, message: "No attachment \(attachment.id.rawValue)"))
        #expect(await session.send("x", attachments: [attachment]) == false)
        #expect(session.lastSendError?.code == .attachmentNotFound)
        source.failSends(with: nil)
        #expect(await session.send("y"))
        #expect(session.lastSendError == nil)
        await session.stop()
    }
}
