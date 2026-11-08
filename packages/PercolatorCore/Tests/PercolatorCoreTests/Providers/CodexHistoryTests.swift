import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Synchronization
import Testing

/// What the recorded `resume` run (launch 1: a short-lived reader resuming the thread and paging it, as readers did
/// before the real-Codex pass) and the other recordings hold, and builders for scenarios made in code from those
/// recorded items (fixtures are never edited): readers now `thread/read` (`read()`), never resume.
enum CodexRecorded {
    /// Launch 1 of `resume`: `initialize`, `initialized`, `thread/resume`, two pages of `thread/items/list`, then
    /// `thread/turns/list`, then a turn.
    static func readerLaunch() throws -> [String] { try FakeCodex.scenario("resume", launch: 1) }

    /// `initialize`, its answer, `initialized`.
    static func preamble() throws -> [String] { Array(try readerLaunch().prefix(3)) }

    /// `thread/read {threadId}` and its answer: the recorded resume's thread with the model and effort a metadata read
    /// reports on it, `notLoaded` (no process holds it). Built from the recording: a reader never resumes (0.165.0
    /// refuses a second writer), and the recording predates that finding.
    static func read() throws -> [String] {
        ["#request thread/read", answer("thread/read", try readResult())]
    }

    static func readResult() throws -> JSONValue {
        let resumed = try #require(try answers("thread/resume").first?["result"])
        let thread = try #require(resumed["thread"])
        return .object(["thread": with(thread, [
            "model": resumed["model"] ?? .null, "reasoningEffort": resumed["reasoningEffort"] ?? .null,
            "status": .object(["type": .string("notLoaded")]),
        ])])
    }

    /// The recorded rebuild as a reader makes it now: `thread/read`, then the recorded pages of items and the turns.
    static func rebuild() throws -> [String] {
        let steps = try readerLaunch()
        let first = try #require(steps.firstIndex(of: "#request thread/items/list"))
        let end = try #require(steps.firstIndex { $0.contains("@ID:thread/turns/list@") })
        // The answers only: the notifications Codex sent around them followed the recorded resume (token usage it replayed).
        return try preamble() + read() + steps[first ... end].filter { $0.hasPrefix("#") || $0.contains("@ID:") }
    }

    /// An error answer to the last `method` request with Codex's JSON-RPC `code`.
    static func refusal(_ method: String, _ message: String, code: Int) -> String {
        refusal(method, message).replacingOccurrences(of: "-32600", with: "\(code)")
    }

    /// The recorded answers to `method` in launch 1, decoded (their id placeholder read as 0).
    static func answers(_ method: String) throws -> [JSONValue] {
        try readerLaunch().filter { $0.contains("@ID:\(method)@") }.map {
            try JSONDecoder().decode(JSONValue.self, from: Data($0.replacingOccurrences(of: "@ID:\(method)@", with: "0").utf8))
        }
    }

    /// Every item entry of the two recorded pages, newest first.
    static func entries() throws -> [JSONValue] {
        try answers("thread/items/list").flatMap { $0["result"]?["data"]?.arrayValue ?? [] }
    }

    static let thread = "01a193b7-e60f-78a3-8e1e-4affa8ca2d6e"

    /// A recorded entry's item of `type` (the first, newest first).
    static func item(_ type: String) throws -> JSONValue {
        try #require(try entries().compactMap { $0["item"] }.first { $0["type"] == .string(type) })
    }

    /// `value` (an object) with `changes` applied.
    static func with(_ value: JSONValue, _ changes: [String: JSONValue]) -> JSONValue {
        var object = value.objectValue ?? [:]
        for (key, change) in changes { object[key] = change }
        return .object(object)
    }

    /// An entry of `turn` holding the recorded `type` item under `id` (an agent message saying `text`).
    static func entry(_ type: String, id: String, turn: String, text: String? = nil, images: [String] = [], at milliseconds: Double = 1_793_479_670_000, status: String? = nil) throws -> JSONValue {
        var changes: [String: JSONValue] = ["id": .string(id)]
        if let text, type == "agentMessage" { changes["text"] = .string(text) }
        if type == "userMessage", text != nil || !images.isEmpty {
            var content: [JSONValue] = []
            if let text { content.append(.object(["type": .string("text"), "text": .string(text), "text_elements": .array([])])) }
            content += images.map { .object(["type": .string("localImage"), "path": .string($0)]) }
            changes["content"] = .array(content)
        }
        if let status { changes["status"] = .string(status) }
        return .object([
            "turnId": .string(turn), "item": with(try item(type), changes),
            "startedAtMs": .number(milliseconds), "completedAtMs": .number(milliseconds + 1),
        ])
    }

    /// A turn as `thread/turns/list` lists it, from the recorded one.
    static func turn(_ id: String, status: String = "completed", durationMs: Int = 100) throws -> JSONValue {
        let recorded = try #require(try answers("thread/turns/list").first?["result"]?["data"]?.arrayValue?.first)
        return with(recorded, ["id": .string(id), "status": .string(status), "durationMs": .number(Double(durationMs)), "items": .array([])])
    }

    static func page(_ data: [JSONValue], next: String? = nil, backwards: String? = nil) -> JSONValue {
        .object(["data": .array(data), "nextCursor": next.map(JSONValue.string) ?? .null, "backwardsCursor": backwards.map(JSONValue.string) ?? .null])
    }

    /// The answer to the last `method` request (`FakeCodex`'s `@ID:<method>@`).
    static func answer(_ method: String, _ result: JSONValue) -> String {
        line(["id": .string("__ID__"), "result": result]).replacingOccurrences(of: #""__ID__""#, with: "@ID:\(method)@")
    }

    /// An error answer to the last `method` request.
    static func refusal(_ method: String, _ message: String) -> String {
        line(["id": .string("__ID__"), "error": .object(["code": .number(-32_600), "message": .string(message)])])
            .replacingOccurrences(of: #""__ID__""#, with: "@ID:\(method)@")
    }

    /// The answer a `#serve` step gives (`@ID@`).
    static func served(_ result: JSONValue) -> String {
        line(["id": .string("__ID__"), "result": result]).replacingOccurrences(of: #""__ID__""#, with: "@ID@")
    }

    private static func line(_ object: [String: JSONValue]) -> String {
        String(decoding: CodexWire.line(.object(object)).dropLast(), as: UTF8.self)
    }
}

/// `CodexProvider`'s history through a short-lived app-server, against `FakeCodex`: the rebuild (paging, budget, turn
/// results, failures), the thread check, the hand-off mirror, the adoption lookup and the catalog probe.
@Suite(.timeLimit(.minutes(1))) struct CodexHistoryTests {
    typealias Recorded = CodexRecorded

    struct Rig {
        let temp: TempDir
        let fake: FakeCodex
        let registry = ProcessGroupRegistry()
        var provider = CodexProvider()

        init(timeout: Duration = .seconds(10)) throws {
            temp = try TempDir()
            fake = try FakeCodex.make(in: temp.url)
            provider.historyTimeout = timeout
            // The mirror tests poll at their own pace.
            provider.mirrorMinimumInterval = .zero
        }

        var context: HistoryContext { context(attachments: nil) }

        func context(attachments: URL?) -> HistoryContext {
            HistoryContext(
                workspace: temp.url, environment: fake.environment, config: CatalogProbeTests.emptyConfig, registry: registry, binary: fake.executable,
                attachmentDirectory: attachments
            )
        }

        func requests(_ method: String) -> [JSONValue] {
            fake.stdinMessages().filter { $0["method"] == .string(method) }.compactMap { $0["params"] }
        }

        func expectEveryLaunchGone() {
            for index in fake.launchPIDs().indices { #expect(fake.launchHasExited(index), "launch \(index) still runs") }
            #expect(registry.live.isEmpty)
        }
    }

    // MARK: Attachments (a real store directory: `AttachmentResolutionTests.makeStore`)

    private struct MissingUserMessage: Error {}

    private static func userMessage(_ entry: JSONValue, directory: URL?) throws -> UserMessage {
        let (events, _) = CodexHistory.events(for: entry, turnStatus: "completed", attachmentDirectory: directory)
        guard case .userMessage(let message)? = events.first else { throw MissingUserMessage() }
        return message
    }

    private static func path(_ directory: URL, _ info: AttachmentInfo, _ name: String) -> String {
        "\(directory.path)/\(info.id.rawValue)/\(name)"
    }

    private static func placeholder(_ info: AttachmentInfo, _ number: Int?) -> PromptAttachment {
        PromptAttachment(number: number ?? AttachmentResolution.unnumbered, id: info.id, info: nil)
    }

    private static func contentEntry(_ id: String, _ content: [JSONValue]) throws -> JSONValue {
        let item = CodexRecorded.with(try CodexRecorded.item("userMessage"), ["id": .string(id), "content": .array(content)])
        return .object(["item": item, "startedAtMs": .number(1)])
    }

    private static func text(_ text: String) -> JSONValue { .object(["type": .string("text"), "text": .string(text)]) }
    private static func local(_ path: String) -> JSONValue { .object(["type": .string("localImage"), "path": .string(path)]) }

    @Test func aUserMessageWithAStoreImageIsNumberedByTheTokenBeforeIt() throws {
        let (temp, directory) = try AttachmentResolutionTests.makeStore()
        defer { temp.remove() }
        let image = AttachmentResolutionTests.image
        let entry = try Recorded.entry("userMessage", id: "u1", turn: "t", text: "look [Image #2]", images: [Self.path(directory, image, ImageNormalizer.convertedName)])
        let message = try Self.userMessage(entry, directory: directory)
        #expect(message.text == "look [Image #2]")
        #expect(message.attachments == [Self.placeholder(image, 2)])
    }

    @Test func imagesOutsideTheStoreOrMissingAreOmittedAndAnImageOnlyMessageIsKept() throws {
        let (temp, directory) = try AttachmentResolutionTests.makeStore()
        defer { temp.remove() }
        let image = AttachmentResolutionTests.image
        for path in ["/tmp/x/a.png", Self.path(directory, image, "missing.png"), Self.path(directory, image, "link.png")] {
            let message = try Self.userMessage(Recorded.entry("userMessage", id: "u2", turn: "t", images: [path]), directory: directory)
            #expect(message.text == "")
            #expect(message.attachments == nil)
        }
        // No directory (no store): none is accepted.
        let real = Self.path(directory, image, "shot.png")
        #expect(try Self.userMessage(Recorded.entry("userMessage", id: "u2", turn: "t", images: [real]), directory: nil).attachments == nil)
    }

    @Test func aStoreImageWithoutATokenIsUnnumbered() throws {
        let (temp, directory) = try AttachmentResolutionTests.makeStore()
        defer { temp.remove() }
        let image = AttachmentResolutionTests.image
        let message = try Self.userMessage(Recorded.entry("userMessage", id: "u3", turn: "t", images: [Self.path(directory, image, "shot.png")]), directory: directory)
        #expect(message.attachments?.map(\.number) == [AttachmentResolution.unnumbered])
    }

    @Test func textAroundImagesIsJoinedAsTypedAndEachImageTakesItsOwnToken() throws {
        let (temp, directory) = try AttachmentResolutionTests.makeStore()
        defer { temp.remove() }
        let (one, two) = (AttachmentResolutionTests.image, AttachmentResolutionTests.image2)
        let entry = try Self.contentEntry("u4", [
            Self.text("a [Image #1]"), Self.local(Self.path(directory, one, "shot.png")),
            Self.text(" b [Image #4]"), Self.local("/elsewhere/q.png"), Self.local(Self.path(directory, two, "two.png")),
            Self.text(" end"),
        ])
        let message = try Self.userMessage(entry, directory: directory)
        #expect(message.text == "a [Image #1] b [Image #4] end")
        // The second store image follows the foreign image, not a token: unnumbered.
        #expect(message.attachments == [Self.placeholder(one, 1), Self.placeholder(two, nil)])
    }

    @Test func aUrlImageIsIgnoredAndEndsTheTokenRunOfTheImageAfterIt() throws {
        let (temp, directory) = try AttachmentResolutionTests.makeStore()
        defer { temp.remove() }
        let one = AttachmentResolutionTests.image
        let entry = try Self.contentEntry("u5", [
            Self.text("a [Image #3]"), .object(["type": .string("image"), "url": .string("https://example.com/x.png")]),
            Self.local(Self.path(directory, one, "shot.png")),
        ])
        #expect(try Self.userMessage(entry, directory: directory).attachments == [Self.placeholder(one, nil)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aRebuildResolvesStoreImagesOnlyWithTheAgentsAttachmentDirectory() async throws {
        let (store, directory) = try AttachmentResolutionTests.makeStore()
        defer { store.remove() }
        let image = AttachmentResolutionTests.image
        let entry = try Recorded.entry("userMessage", id: "u1", turn: "t0", text: "look [Image #2]", images: [Self.path(directory, image, ImageNormalizer.convertedName)])
        for (attachments, expected) in [(directory as URL?, [Self.placeholder(image, 2)] as [PromptAttachment]?), (nil, nil)] {
            let rig = try Rig()
            defer { rig.temp.remove() }
            try rig.fake.enqueue(try Recorded.preamble() + Recorded.read() + [
                "#request thread/items/list", Recorded.answer("thread/items/list", Recorded.page([entry])),
                "#request thread/turns/list", Recorded.answer("thread/turns/list", Recorded.page([try Recorded.turn("t0")])),
            ])
            let history = try #require(await rig.provider.rebuildHistory(
                conversationID: Recorded.thread, context: rig.context(attachments: attachments), byteBudget: 1 << 20
            ))
            let events = history.records.flatMap(\.events)
            guard case .userMessage(let message)? = events.first else { Issue.record("no user message"); return }
            #expect(message.text == "look [Image #2]")
            #expect(message.attachments == expected)
            // Through the supervisor's resolver the placeholder becomes the entry with its number.
            let resolver = AttachmentResolver(index: [image.id: image], directory: directory)
            guard case .userMessage(let resolved) = resolver.resolve(events[0]) else { return }
            #expect(resolved.attachments == (expected == nil ? nil : [PromptAttachment(number: 2, id: image.id, info: image)]))
            rig.expectEveryLaunchGone()
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aMirrorPublishesStoreImagesWhenGivenTheAttachmentDirectory() async throws {
        let (store, directory) = try AttachmentResolutionTests.makeStore()
        defer { store.remove() }
        let image = AttachmentResolutionTests.image
        let rig = try Rig()
        defer { rig.temp.remove() }
        let old = try Recorded.entry("agentMessage", id: "msg-old", turn: "t0", text: "already shown")
        try rig.fake.enqueue(try Self.mirrorScript(newest: [old], backwards: "anchor"))
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([old])))
        let published = Published()
        let mirror = await rig.provider.makeMirror(
            conversationID: Recorded.thread, context: rig.context(attachments: directory), interval: .milliseconds(20), publish: published.publish
        )
        await mirror.start()
        let prompt = try Recorded.entry("userMessage", id: "user-1", turn: "t1", text: "see [Image #1]", images: [Self.path(directory, image, "shot.png")])
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([old, prompt])))
        #expect(await TerminalProbe.eventually { Self.userTexts(published.conversation) == ["see [Image #1]"] })
        let message = published.all.compactMap { event -> UserMessage? in if case .userMessage(let message) = event { message } else { nil } }.first
        #expect(message?.attachments == [Self.placeholder(image, 1)])
        await mirror.stop()
        rig.expectEveryLaunchGone()
    }

    static func conversation(_ history: RebuiltHistory) -> Conversation {
        AgentSupervisor.rebuildConversation(history, turns: [])
    }

    static func isUser(_ item: ConversationItem) -> Bool {
        if case .user = item { true } else { false }
    }

    static func userTexts(_ conversation: Conversation) -> [String] {
        conversation.items.compactMap { if case .user(let message) = $0 { message.text } else { nil } }
    }

    static func assistantTexts(_ conversation: Conversation) -> [String] {
        conversation.items.compactMap { item -> String? in
            guard case .assistant(let message) = item, case .text(let text)? = message.blocks.first else { return nil }
            return text
        }
    }

    // MARK: Rebuild

    @Test(.timeLimit(.minutes(1)))
    func aRecordedThreadRebuildsAcrossItsTwoPagesAsItsLiveTurnsShowedIt() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.rebuild())

        let history = try #require(await rig.provider.rebuildHistory(
            conversationID: Recorded.thread, context: rig.context, byteBudget: rig.provider.historyByteBudget
        ))
        // A metadata read, never a resume: 0.165.0 refuses a second writer while the agent's server or a TUI holds the thread.
        #expect(rig.fake.sentMethods() == ["initialize", "initialized", "thread/read", "thread/items/list", "thread/items/list", "thread/turns/list"])
        #expect(rig.requests("thread/read") == [.object(["threadId": .string(Recorded.thread)])])
        let pages = rig.requests("thread/items/list")
        #expect(pages.map { $0["sortDirection"] } == [.string("desc"), .string("desc")])
        #expect(pages[0]["cursor"] == nil)
        let firstNext = try #require(try Recorded.answers("thread/items/list").first?["result"]?["nextCursor"]?.stringValue)
        #expect(pages[1]["cursor"] == .string(firstNext), "the second page follows the first's nextCursor")
        #expect(rig.requests("thread/read").first?["includeTurns"] == nil, "metadata only")
        #expect(history.hasTurnResults)
        #expect(history.info?.model == "gpt-6.1-sol", "the read's thread metadata")
        #expect(history.info?.effort == "low")
        #expect(history.info?.conversationID == Recorded.thread)
        #expect(history.contextUsage == nil, "a metadata read replays no token usage")
        #expect(history.records.allSatisfy { $0.timestamp != nil })
        rig.expectEveryLaunchGone()

        // The same rows the recorded live turns (launch 0) showed through `CodexConnection`, prompts aside.
        var connection = CodexConnection()
        var live = Conversation()
        for event in CodexReplay.events(try CodexReplay.decode("resume", launch: 0, into: &connection)) { live.apply(event) }
        let rebuilt = Self.conversation(history)
        #expect(rebuilt.items.filter { !Self.isUser($0) } == live.items.filter { !Self.isUser($0) })
        #expect(rebuilt.toolResults == live.toolResults)
        #expect(Self.userTexts(rebuilt) == [
            "Remember the secret word pineapple. Reply with just ok.", "Run `echo second` in the shell, then reply with just ok.",
        ])
        #expect(rebuilt.items.first.map(Self.isUser) == true)
    }

    /// Three pages of `count` agent messages each (newest first, one turn per page), and their turns.
    static func threePages(count: Int) throws -> (pages: [[JSONValue]], turns: [JSONValue]) {
        var pages: [[JSONValue]] = []
        for page in 0 ..< 3 {
            pages.append(try (0 ..< count).map { index in
                let number = (2 - page) * count + (count - 1 - index)
                return try Recorded.entry("agentMessage", id: "msg_\(number)", turn: "turn-\(2 - page)", text: "reply \(number)", at: Double(1_793_479_670_000 + number * 10))
            })
        }
        return (pages, try (0 ..< 3).reversed().map { try Recorded.turn("turn-\($0)") })
    }

    @Test(.timeLimit(.minutes(1)))
    func aRebuildPagesToTheEndWhenEverythingFits() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let (pages, turns) = try Self.threePages(count: 2)
        try rig.fake.enqueue(try Recorded.preamble() + Recorded.read() + [
            "#request thread/items/list", Recorded.answer("thread/items/list", Recorded.page(pages[0], next: "c1")),
            "#request thread/items/list", Recorded.answer("thread/items/list", Recorded.page(pages[1], next: "c2")),
            "#request thread/items/list", Recorded.answer("thread/items/list", Recorded.page(pages[2])),
            "#request thread/turns/list", Recorded.answer("thread/turns/list", Recorded.page(turns)),
        ])
        let history = try #require(await rig.provider.rebuildHistory(conversationID: Recorded.thread, context: rig.context, byteBudget: 1 << 20))
        #expect(rig.requests("thread/items/list").map { $0["cursor"]?.stringValue } == [nil, "c1", "c2"])
        let conversation = Self.conversation(history)
        #expect(Self.assistantTexts(conversation) == (0 ..< 6).map { "reply \($0)" }, "oldest first")
        // A result after each turn's last item, saying the turn's last reply.
        let results = conversation.items.compactMap { if case .turnResult(let result) = $0 { result } else { nil } }
        #expect(results.map(\.text) == ["reply 1", "reply 3", "reply 5"])
        #expect(results.allSatisfy { $0.subtype == "success" && !$0.isError && $0.durationMs == 100 })
        if case .turnResult = conversation.items[2] {} else { Issue.record("turn 0's result follows its last item") }
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRebuildStopsAtTheByteBudgetKeepingTheNewestItems() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let (pages, turns) = try Self.threePages(count: 2)
        let size = CodexWire.line(pages[0][0]).count
        // The scenario ends after the second page: a third `thread/items/list` would fail the fake.
        try rig.fake.enqueue(try Recorded.preamble() + Recorded.read() + [
            "#request thread/items/list", Recorded.answer("thread/items/list", Recorded.page(pages[0], next: "c1")),
            "#request thread/items/list", Recorded.answer("thread/items/list", Recorded.page(pages[1], next: "c2")),
            "#request thread/turns/list", Recorded.answer("thread/turns/list", Recorded.page(turns)),
        ])
        let history = try #require(await rig.provider.rebuildHistory(conversationID: Recorded.thread, context: rig.context, byteBudget: size * 3 + size / 2))
        #expect(rig.requests("thread/items/list").count == 2)
        let conversation = Self.conversation(history)
        #expect(Self.assistantTexts(conversation) == ["reply 3", "reply 4", "reply 5"], "the newest that fit, oldest first")
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewestItemBiggerThanTheBudgetIsStillKept() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let (pages, turns) = try Self.threePages(count: 2)
        try rig.fake.enqueue(try Recorded.preamble() + Recorded.read() + [
            "#request thread/items/list", Recorded.answer("thread/items/list", Recorded.page(pages[0], next: "c1")),
            "#request thread/turns/list", Recorded.answer("thread/turns/list", Recorded.page(turns)),
        ])
        let history = try #require(await rig.provider.rebuildHistory(conversationID: Recorded.thread, context: rig.context, byteBudget: 10))
        #expect(Self.assistantTexts(Self.conversation(history)) == ["reply 5"], "the newest item alone, cut later by the window")
        #expect(rig.requests("thread/items/list").count == 1)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aRebuildIsBoundedOverallWhenCodexAnswersEachPageSlowly() async throws {
        var rig = try Rig(timeout: .seconds(3))
        rig.provider.historySlack = .zero
        defer { rig.temp.remove() }
        // Ten pages, each answered inside the request timeout: 15 s in all against a 6 s deadline (wide enough that a loaded machine still reads a page).
        var steps = try Recorded.preamble() + Recorded.read()
        for page in 0 ..< 10 {
            let entry = try Recorded.entry("agentMessage", id: "msg_\(page)", turn: "turn-0", text: "reply \(page)")
            steps += ["#request thread/items/list", "#sleep 1.5", Recorded.answer("thread/items/list", Recorded.page([entry], next: "c\(page + 1)"))]
        }
        try rig.fake.enqueue(steps)
        let history = await rig.provider.rebuildHistory(conversationID: Recorded.thread, context: rig.context, byteBudget: 1 << 20)
        // Counted rather than timed: wall-clock bounds flake when the whole lane loads the machine.
        #expect(rig.requests("thread/items/list").count < 10)
        let kept = try #require(history, "what was read before the deadline")
        #expect(!kept.records.isEmpty)
        #expect(!kept.hasTurnResults, "the turns couldn't be listed in time")
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func anEmptyThreadRebuildsAsNothingButIsNotMissing() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + Recorded.read() + [
            "#request thread/items/list", Recorded.answer("thread/items/list", Recorded.page([])),
            "#request thread/turns/list", Recorded.answer("thread/turns/list", Recorded.page([])),
        ])
        let history = try #require(await rig.provider.rebuildHistory(conversationID: Recorded.thread, context: rig.context, byteBudget: 1 << 20))
        #expect(history.records.isEmpty)
        #expect(history.hasTurnResults)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aThreadCodexCantReadHasNoHistoryAndIsGone() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        // What 0.165.0 answers a metadata read of a thread it has no rollout for.
        let refused = try Recorded.preamble() + ["#request thread/read", Recorded.refusal("thread/read", "thread not loaded: \(Recorded.thread)")]
        try rig.fake.enqueue(refused)
        try rig.fake.enqueue(refused)
        #expect(await rig.provider.rebuildHistory(conversationID: Recorded.thread, context: rig.context, byteBudget: 1 << 20) == nil)
        #expect(await !rig.provider.hasConversation(Recorded.thread, context: rig.context, searchAllFolders: true))
        #expect(!rig.fake.sentMethods().contains("thread/items/list"))
        #expect(!rig.fake.sentMethods().contains("thread/resume"))
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aThreadTheShortLivedServerCanReadIsKeptWithoutResumingIt() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + Recorded.read())
        #expect(await rig.provider.hasConversation(Recorded.thread, context: rig.context, searchAllFolders: false))
        // A resume here would fail while the agent's idle server or a TUI holds the thread ("already has an active writer").
        #expect(rig.fake.sentMethods() == ["initialize", "initialized", "thread/read"])
        #expect(rig.requests("thread/read") == [.object(["threadId": .string(Recorded.thread)])])
        #expect(rig.fake.launches() == [["app-server", "--listen", "stdio://"]])
        #expect(rig.fake.launchDirectories().map(CodexDaemonTests.resolved) == [CodexDaemonTests.resolved(rig.temp.url.path)])
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCheckThatTimesOutKeepsTheThreadAndItsProcessIsKilled() async throws {
        let rig = try Rig(timeout: .milliseconds(300))
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request thread/read", "#hang"])
        #expect(await rig.provider.hasConversation(Recorded.thread, context: rig.context, searchAllFolders: true), "it may still be live")
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCodexExitingDuringTheCheckMeansTheThreadIsGone() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request thread/read", "#exit 1"])
        #expect(await !rig.provider.hasConversation(Recorded.thread, context: rig.context, searchAllFolders: true))
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCheckWhoseServerCantStartOrInitializeKeepsTheThread() async throws {
        let rig = try Rig(timeout: .milliseconds(300))
        defer { rig.temp.remove() }
        // Exits before answering `initialize`, then never answers it.
        try rig.fake.enqueue(["#exit 1"])
        try rig.fake.enqueue(["#read", "#hang"])
        #expect(await rig.provider.hasConversation(Recorded.thread, context: rig.context, searchAllFolders: true))
        #expect(await rig.provider.hasConversation(Recorded.thread, context: rig.context, searchAllFolders: true))
        #expect(!rig.fake.sentMethods().contains("thread/read"))
        // No binary to check with: the launch says so itself.
        var context = rig.context
        context.binary = nil
        #expect(await rig.provider.hasConversation(Recorded.thread, context: context, searchAllFolders: true))
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func noBinaryOrAnInvalidIDReadsNothingAndSpawnsNothing() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        var context = rig.context
        context.binary = nil
        #expect(await rig.provider.rebuildHistory(conversationID: Recorded.thread, context: context, byteBudget: 1 << 20) == nil)
        #expect(await rig.provider.conversationsCreated(since: .distantPast, excluding: [], context: context).isEmpty)
        #expect(await !rig.provider.hasConversation("-h", context: rig.context, searchAllFolders: true))
        #expect(await rig.provider.rebuildHistory(conversationID: "--x", context: rig.context, byteBudget: 1 << 20) == nil)
        #expect(rig.fake.launchPIDs().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func turnsThatCantBeListedLeaveTheResultsToTheTurnLog() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let (pages, _) = try Self.threePages(count: 1)
        try rig.fake.enqueue(try Recorded.preamble() + Recorded.read() + [
            "#request thread/items/list", Recorded.answer("thread/items/list", Recorded.page(pages[0])),
            "#request thread/turns/list", Recorded.refusal("thread/turns/list", "nope"),
        ])
        let history = try #require(await rig.provider.rebuildHistory(conversationID: Recorded.thread, context: rig.context, byteBudget: 1 << 20))
        #expect(!history.hasTurnResults)
        #expect(history.records.count == 1)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func turnsListedOnlyInPartLeaveEveryResultToTheTurnLog() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let (pages, turns) = try Self.threePages(count: 1)
        try rig.fake.enqueue(try Recorded.preamble() + Recorded.read() + [
            "#request thread/items/list", Recorded.answer("thread/items/list", Recorded.page(pages[0] + pages[1] + pages[2])),
            "#request thread/turns/list", Recorded.answer("thread/turns/list", Recorded.page([turns[0]], next: "t1")),
            "#request thread/turns/list", Recorded.refusal("thread/turns/list", "nope"),
        ])
        let history = try #require(await rig.provider.rebuildHistory(conversationID: Recorded.thread, context: rig.context, byteBudget: 1 << 20))
        #expect(rig.requests("thread/turns/list").count == 2)
        #expect(!history.hasTurnResults)
        #expect(Self.conversation(history).items.allSatisfy { if case .turnResult = $0 { false } else { true } }, "none of its own, so none twice")
        #expect(history.records.count == 3)
        rig.expectEveryLaunchGone()
    }

    @Test func aCommandCutOffByAnInterruptIsClosedAsTheLiveTurnClosedIt() throws {
        let command = try Recorded.entry("commandExecution", id: "exec-1", turn: "t1", status: "inProgress")
        let reply = try Recorded.entry("agentMessage", id: "msg-1", turn: "t0", text: "earlier")
        let records = CodexHistory.records([reply, command], turns: ["t0": try Recorded.turn("t0"), "t1": try Recorded.turn("t1", status: "interrupted")])
        var conversation = Conversation()
        for record in records { for event in record.events { conversation.apply(event) } }
        #expect(conversation.toolResults["exec-1"] == CodexItemMapper.unfinished(toolUseID: "exec-1", reason: .turnEnded(status: "interrupted")))
        let results = conversation.items.compactMap { if case .turnResult(let result) = $0 { result } else { nil } }
        #expect(results.map(\.subtype) == ["success", "interrupted"])
        #expect(results.first?.text == "earlier")
        // A turn still running: the row stays open and no result is made up.
        let running = CodexHistory.records([command], turns: ["t1": try Recorded.turn("t1", status: "inProgress")])
        #expect(running.count == 1)
        #expect(!running[0].events.contains { if case .toolResult = $0 { true } else { false } })
    }

    /// Codex 0.165.0 lists a thread's items by completion: an interrupted turn's command, killed after the next turn has
    /// started, is listed among that turn's items (seen in the real-Codex run). The rebuild shows it in its own turn, as
    /// the live turn did, and each turn's result once.
    @Test func anItemCompletedAfterTheNextTurnStartedStaysInItsOwnTurn() throws {
        let entries = [
            try Recorded.entry("userMessage", id: "user-0", turn: "t0", text: "loop"),
            try Recorded.entry("agentMessage", id: "msg-0", turn: "t0", text: "running it"),
            try Recorded.entry("userMessage", id: "user-1", turn: "t1", text: "still there?"),
            try Recorded.entry("agentMessage", id: "msg-1", turn: "t1", text: "still here"),
            try Recorded.entry("commandExecution", id: "exec-0", turn: "t0", status: "failed"),
            try Recorded.entry("userMessage", id: "user-2", turn: "t2", text: "next"),
        ]
        let turns = ["t0": try Recorded.turn("t0", status: "interrupted"), "t1": try Recorded.turn("t1"), "t2": try Recorded.turn("t2")]
        var conversation = Conversation()
        for record in CodexHistory.records(entries, turns: turns) { for event in record.events { conversation.apply(event) } }
        let results = conversation.items.compactMap { if case .turnResult(let result) = $0 { result.subtype } else { nil } }
        #expect(results == ["interrupted", "success", "success"], "one result per turn")
        let order = conversation.items.map { item -> String in
            switch item {
            case .user(let message): message.id
            case .assistant(let message): message.id
            case .turnResult(let result): "result:\(result.subtype)"
            default: "other"
            }
        }
        #expect(order == ["user-0", "msg-0", "exec-0", "result:interrupted", "user-1", "msg-1", "result:success", "user-2", "result:success"])
    }

    // MARK: Hand-off mirror

    /// A mirror script: the server opens and, with nothing in between (no resume: 0.165.0 refuses one while the TUI
    /// writes the thread, and lists it all the same), lists its newest page (`newest`, with `next` beside `backwards`
    /// as Codex gives both), then answers every forward page from the file `page`.
    static func mirrorScript(newest: [JSONValue], backwards: String?, next: String? = nil) throws -> [String] {
        try Recorded.preamble() + [
            "#request thread/items/list", Recorded.answer("thread/items/list", Recorded.page(newest, next: next, backwards: backwards)),
            "#serve thread/items/list page",
        ]
    }

    final class Published: Sendable {
        let events = Mutex<[AgentEvent]>([])
        var publish: @Sendable (AgentEvent) -> Void { { event in self.events.withLock { $0.append(event) } } }
        var all: [AgentEvent] { events.withLock { $0 } }
        var conversation: Conversation {
            var conversation = Conversation()
            for event in all { conversation.apply(event) }
            return conversation
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aMirrorPublishesWhatTheTuiAddsFromTheThreadsEndAndStopsCleanly() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let old = try Recorded.entry("agentMessage", id: "msg-old", turn: "t0", text: "already shown")
        try rig.fake.enqueue(try Self.mirrorScript(newest: [old], backwards: "anchor"))
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([old])))
        let published = Published()
        let mirror = await rig.provider.makeMirror(conversationID: Recorded.thread, context: rig.context, interval: .milliseconds(20), publish: published.publish)
        #expect(rig.fake.launchPIDs().isEmpty, "nothing runs before start")

        await mirror.start()
        #expect(rig.fake.launchPIDs().count == 1)
        #expect(await TerminalProbe.eventually { rig.requests("thread/items/list").count >= 3 })
        #expect(published.all.isEmpty, "what the thread held at start is already in the conversation")

        // The TUI runs a turn: its prompt, a command still running, then its reply.
        let prompt = try Recorded.entry("userMessage", id: "user-1", turn: "t1", text: "from the TUI")
        let running = try Recorded.entry("commandExecution", id: "exec-1", turn: "t1", status: "inProgress")
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([old, prompt, running])))
        #expect(await TerminalProbe.eventually { Self.userTexts(published.conversation) == ["from the TUI"] })
        #expect(published.conversation.toolResults.isEmpty, "a running command waits")
        let done = try Recorded.entry("commandExecution", id: "exec-1", turn: "t1")
        let reply = try Recorded.entry("agentMessage", id: "msg-1", turn: "t1", text: "done in the TUI")
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([old, prompt, done, reply])))
        #expect(await TerminalProbe.eventually { Self.assistantTexts(published.conversation) == ["done in the TUI"] })
        #expect(published.conversation.toolResults["exec-1"]?.isError == false)
        // Forward from the newest item's position, oldest first (the newest item listed has no cursor to re-anchor at).
        let forward = rig.requests("thread/items/list").dropFirst().filter { $0["sortDirection"] == .string("asc") }
        #expect(forward.allSatisfy { $0["cursor"] == .string("anchor") })
        #expect(rig.requests("thread/items/list").first?["sortDirection"] == .string("desc"))

        await mirror.stop()
        #expect(rig.fake.launchHasExited(0))
        #expect(rig.fake.sentMethods().filter { $0 != "thread/items/list" } == ["initialize", "initialized"], "it only lists items: no resume, no read")
        rig.expectEveryLaunchGone()
        // Its polling ended and its server is gone: nothing reads the thread any more.
        let count = published.all.count
        let reads = rig.requests("thread/items/list").count
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([old, prompt, done, reply, try Recorded.entry("agentMessage", id: "msg-2", turn: "t2", text: "late")])))
        #expect(rig.requests("thread/items/list").count == reads)
        #expect(published.all.count == count, "nothing is published once stop returns")
        // Each item once.
        #expect(Self.userTexts(published.conversation) == ["from the TUI"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aMirrorsStopReadsWhatWasWrittenJustBefore() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Self.mirrorScript(newest: [], backwards: nil))
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([])))
        let published = Published()
        // No poll before the stop: only its final read can see the reply.
        let mirror = await rig.provider.makeMirror(conversationID: Recorded.thread, context: rig.context, interval: .seconds(600), publish: published.publish)
        await mirror.start()
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([try Recorded.entry("agentMessage", id: "msg-1", turn: "t1", text: "last words")])))
        await mirror.stop()
        #expect(Self.assistantTexts(published.conversation) == ["last words"])
        // An empty thread is read forward from its start.
        #expect(rig.requests("thread/items/list").last?["cursor"] == nil)
        rig.expectEveryLaunchGone()
        await mirror.start()
        #expect(rig.fake.launchPIDs().count == 1, "a stopped mirror never starts again")
    }

    @Test(.timeLimit(.minutes(1)))
    func aMirrorStoppedBeforeItStartsOrDroppedSpawnsNothing() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let published = Published()
        let stopped = await rig.provider.makeMirror(conversationID: Recorded.thread, context: rig.context, interval: .milliseconds(10), publish: published.publish)
        await stopped.stop()
        await stopped.start()
        do {
            _ = await rig.provider.makeMirror(conversationID: Recorded.thread, context: rig.context, interval: .milliseconds(10), publish: published.publish)
        }
        // Making one acquires nothing and only `start()` spawns: there is nothing to wait for.
        #expect(rig.fake.launchPIDs().isEmpty)
        #expect(published.all.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMirrorWhoseFirstReadIsRefusedStopsWithoutPolling() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        // What 0.165.0 answers `thread/items/list` for a thread it doesn't have.
        try rig.fake.enqueue(try Recorded.preamble() + [
            "#request thread/items/list", Recorded.refusal("thread/items/list", "thread/items/list is not supported yet", code: -32_601),
        ])
        let published = Published()
        let mirror = await rig.provider.makeMirror(conversationID: Recorded.thread, context: rig.context, interval: .milliseconds(10), publish: published.publish)
        await mirror.start()
        await mirror.stop()
        #expect(rig.requests("thread/items/list").count == 1, "no poll and no final read")
        #expect(!rig.fake.sentMethods().contains("thread/resume"))
        #expect(published.all.isEmpty)
        rig.expectEveryLaunchGone()
    }

    /// As observed against 0.165.0: a `desc` page gives a `backwardsCursor` (that includes its newest item) and a
    /// `nextCursor` (that doesn't); an `asc` read from the `backwardsCursor` starts with that newest item again.
    @Test(.timeLimit(.minutes(1)))
    func aMirrorReadsForwardFromTheBackwardsCursorAndSkipsTheAnchorItLists() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let older = try Recorded.entry("agentMessage", id: "msg-older", turn: "t0", text: "older")
        // The newest item is a command an ended turn left running: it is the anchor, seen, and never waited on.
        let anchor = try Recorded.entry("commandExecution", id: "exec-anchor", turn: "t0", status: "inProgress")
        try rig.fake.enqueue(try Self.mirrorScript(newest: [anchor, older], backwards: "back-anchor", next: "next-older"))
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([anchor])))
        let published = Published()
        let mirror = await rig.provider.makeMirror(conversationID: Recorded.thread, context: rig.context, interval: .milliseconds(20), publish: published.publish)
        await mirror.start()
        #expect(await TerminalProbe.eventually { rig.requests("thread/items/list").count >= 3 })
        #expect(published.all.isEmpty, "the anchor the forward page includes is already in the conversation")

        let prompt = try Recorded.entry("userMessage", id: "user-1", turn: "t1", text: "from the TUI")
        let reply = try Recorded.entry("agentMessage", id: "msg-1", turn: "t1", text: "done in the TUI")
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([anchor, prompt, reply])))
        #expect(await TerminalProbe.eventually { Self.assistantTexts(published.conversation) == ["done in the TUI"] })
        await mirror.stop()

        let conversation = published.conversation
        #expect(Self.userTexts(conversation) == ["from the TUI"])
        #expect(!CodexDaemonTests.hasToolUse("exec-anchor", in: conversation), "the anchor is never published")
        #expect(conversation.toolResults["exec-anchor"] == nil)
        let forward = rig.requests("thread/items/list").filter { $0["sortDirection"] == .string("asc") }
        #expect(!forward.isEmpty)
        #expect(forward.allSatisfy { $0["cursor"] != .string("next-older") }, "never the nextCursor, which reads away from the end")
        #expect(forward.first?["cursor"] == .string("back-anchor"))
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCommandLeftRunningByAnEndedTurnNeverStallsTheMirror() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Self.mirrorScript(newest: [], backwards: nil))
        // Turn t1 left its command running (no `item/completed` ever comes); t2 follows, filling the page; one more
        // item is on the next page.
        let running = try Recorded.entry("commandExecution", id: "exec-1", turn: "t1", status: "inProgress")
        let next = try Recorded.entry("userMessage", id: "user-2", turn: "t2", text: "next turn")
        let replies = try (0 ..< CodexHistory.pageSize - 2).map { try Recorded.entry("agentMessage", id: "msg-\($0)", turn: "t2", text: "reply \($0)") }
        let last = try Recorded.entry("agentMessage", id: "msg-last", turn: "t3", text: "one more")
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([running, next] + replies, next: "p2")))
        try rig.fake.answer("page", when: #""cursor":"p2""#, with: Recorded.served(Recorded.page([last])))
        let published = Published()
        let mirror = await rig.provider.makeMirror(conversationID: Recorded.thread, context: rig.context, interval: .seconds(600), publish: published.publish)
        await mirror.start()
        await mirror.stop()

        let conversation = published.conversation
        #expect(Self.userTexts(conversation) == ["next turn"])
        #expect(Self.assistantTexts(conversation).filter { $0.hasPrefix("reply ") }.count == replies.count)
        #expect(Self.assistantTexts(conversation).last == "one more")
        #expect(CodexDaemonTests.hasToolUse("exec-1", in: conversation))
        #expect(conversation.toolResults["exec-1"] == CodexItemMapper.unfinished(toolUseID: "exec-1", reason: .turnEnded(status: nil)))
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCaughtUpMirrorReanchorsAtTheNewestItemWithoutLosingOne() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let old = try Recorded.entry("agentMessage", id: "msg-old", turn: "t0", text: "already shown")
        try rig.fake.enqueue(try Self.mirrorScript(newest: [old], backwards: "anchor"))
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([old])))
        let published = Published()
        let mirror = await rig.provider.makeMirror(conversationID: Recorded.thread, context: rig.context, interval: .milliseconds(20), publish: published.publish)
        let desc = #""sortDirection":"desc""#
        @Sendable func forward(_ cursor: String) -> Int {
            rig.requests("thread/items/list").filter { $0["sortDirection"] == .string("asc") && $0["cursor"] == .string(cursor) }.count
        }
        @Sendable func reanchors() -> Int { rig.requests("thread/items/list").filter { $0["limit"] == .number(1) }.count }
        await mirror.start()
        #expect(await TerminalProbe.eventually { forward("anchor") >= 3 })
        #expect(reanchors() == 0, "re-reading the one anchor item asks for nothing more")

        // m1 arrives; by the re-anchoring read m2 has come too: the mirror hasn't seen it, so it keeps its cursor.
        let first = try Recorded.entry("agentMessage", id: "msg-1", turn: "t1", text: "first")
        let second = try Recorded.entry("agentMessage", id: "msg-2", turn: "t1", text: "second")
        try rig.fake.answer("page", when: desc, with: Recorded.served(Recorded.page([second], backwards: "a2")))
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([old, first])))
        #expect(await TerminalProbe.eventually { reanchors() >= 2 })
        #expect(Self.assistantTexts(published.conversation) == ["first"])
        #expect(forward("a2") == 0)

        // m2 reaches the forward read: published, then the mirror re-anchors at it.
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([old, first, second])))
        #expect(await TerminalProbe.eventually { forward("a2") >= 1 })
        // From there Codex lists the anchor alone: one item per poll, no more re-anchoring.
        try rig.fake.answer("page", with: Recorded.served(Recorded.page([second])))
        let seenFrom = forward("a2")
        #expect(await TerminalProbe.eventually { forward("a2") >= seenFrom + 2 })
        let settled = reanchors()
        #expect(await TerminalProbe.eventually { forward("a2") >= seenFrom + 5 })
        #expect(reanchors() == settled)
        await mirror.stop()
        #expect(Self.assistantTexts(published.conversation) == ["first", "second"], "each once, none lost")
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aStopDuringAHungStartReturnsAtOnce() async throws {
        let rig = try Rig(timeout: .seconds(30))
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request thread/items/list", "#hang"])
        let published = Published()
        let mirror = await rig.provider.makeMirror(conversationID: Recorded.thread, context: rig.context, interval: .milliseconds(20), publish: published.publish)
        let starting = Task { await mirror.start() }
        #expect(try await rig.fake.waitForStdinLine(containing: #""thread/items/list""#) != nil)
        let stopping = ContinuousClock.now
        await mirror.stop()
        await starting.value
        #expect(ContinuousClock.now - stopping < .seconds(28), "not the first read's 30 s timeout")
        #expect(rig.requests("thread/items/list").count == 1, "no poll and no final read")
        #expect(published.all.isEmpty)
        rig.expectEveryLaunchGone()
    }

    // MARK: Adoption

    static func listedThread(_ id: String, createdAt: Date) throws -> JSONValue {
        let recorded = try #require(try Recorded.answers("thread/resume").first?["result"]?["thread"])
        return Recorded.with(recorded, ["id": .string(id), "createdAt": .number(createdAt.timeIntervalSince1970.rounded(.down))])
    }

    @Test(.timeLimit(.minutes(1)))
    func theThreadsCreatedSinceTheHandoffAreTheNewOnesNotExcluded() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let since = Date(timeIntervalSince1970: 1_793_479_700.4)
        let threads = [
            try Self.listedThread("thread-new", createdAt: since.addingTimeInterval(5)),
            try Self.listedThread("thread-same-second", createdAt: since),
            try Self.listedThread("thread-known", createdAt: since.addingTimeInterval(3)),
            try Self.listedThread("thread-old", createdAt: since.addingTimeInterval(-60)),
        ]
        try rig.fake.enqueue(try Recorded.preamble() + [
            "#request thread/list", Recorded.answer("thread/list", Recorded.page(threads, next: "more")),
        ])
        let created = await rig.provider.conversationsCreated(since: since, excluding: ["thread-known"], context: rig.context)
        #expect(created == ["thread-new", "thread-same-second"])
        // Older threads end the lookup: no second page.
        let requests = rig.requests("thread/list")
        #expect(requests.count == 1)
        #expect(requests.first?["cwd"]?.arrayValue?.contains(.string(rig.temp.url.path)) == true)
        #expect(requests.first?["sortKey"] == .string("created_at"))
        #expect(requests.first?["sortDirection"] == .string("desc"))
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aThreadListCodexRefusesAdoptsNothing() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request thread/list", Recorded.refusal("thread/list", "unknown method")])
        #expect(await rig.provider.conversationsCreated(since: .distantPast, excluding: [], context: rig.context).isEmpty)
        rig.expectEveryLaunchGone()
    }

    // MARK: Catalog probe

    func probe(_ rig: Rig, timeout: Duration = .seconds(10)) async -> CatalogProbeResult? {
        let configuration = rig.provider.probeConfiguration(
            binary: rig.fake.executable, config: CatalogProbeTests.emptyConfig, baseEnvironment: rig.fake.environment, accountOverlay: [:], home: rig.temp.url
        )
        return await rig.provider.probe(configuration, timeout: timeout, registry: rig.registry)
    }

    @Test(.timeLimit(.minutes(1)))
    func theProbeReadsThePlanUsageAndModelsAsRecorded() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(fixture: "catalog")
        let result = try #require(await probe(rig))
        #expect(rig.fake.sentMethods() == ["initialize", "initialized", "model/list", "account/read", "account/rateLimits/read"])
        #expect(result.plan == "plus")
        #expect(result.planRead)
        #expect(result.usage == ProbedUsage(
            fiveHour: UsageWindow(utilization: 0.04, resetsAt: Date(timeIntervalSince1970: 1_793_497_394), durationMinutes: 300),
            sevenDay: UsageWindow(utilization: 0.02, resetsAt: Date(timeIntervalSince1970: 1_794_001_235), durationMinutes: 10_080)
        ))
        #expect(result.commands.isEmpty)
        #expect(result.models.count == 8)
        #expect(result.models.first == ModelInfo(
            value: "gpt-6.1-sol", resolvedModel: "gpt-6.1-sol", displayName: "GPT-6.1-Sol",
            description: result.models.first?.description, effortLevels: ["low", "medium", "high", "xhigh", "max", "ultra"]
        ))
        #expect(result.models.first?.description?.isEmpty == false)
        #expect(result.models.first { $0.value == "gpt-6-luna" }?.effortLevels == ["low", "medium", "high", "xhigh", "max"])
        #expect(rig.fake.launchDirectories().map(CodexDaemonTests.resolved) == [CodexDaemonTests.resolved(rig.temp.url.path)])
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func hiddenModelsAreSkippedAndTheDefaultComesFirst() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let recorded = try #require(try CodexFixtures.lines("catalog").compactMap(\.message).first { (($0["result"] as? [String: Any])?["data"]) != nil })
        let page = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: recorded))["result"]
        var models = try #require(page?["data"]?.arrayValue)
        models[1] = Recorded.with(models[1], ["hidden": .bool(true)])
        models[0] = Recorded.with(models[0], ["isDefault": .bool(false)])
        models[2] = Recorded.with(models[2], ["isDefault": .bool(true)])
        try rig.fake.enqueue(try Recorded.preamble() + [
            "#request model/list", Recorded.answer("model/list", Recorded.page(Array(models.prefix(4)), next: "more")),
            "#request model/list", Recorded.answer("model/list", Recorded.page(Array(models.dropFirst(4)))),
        ] + Self.accountReads())
        let result = try #require(await probe(rig))
        let ids = models.compactMap { $0["id"]?.stringValue }
        #expect(!result.models.map(\.value).contains(ids[1]), "hidden")
        #expect(result.models.first?.value == ids[2], "the default first")
        #expect(result.models.count == 7)
        #expect(rig.requests("model/list").map { $0["cursor"]?.stringValue } == [nil, "more"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbeCodexRefusesOrThatCantStartIsNil() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request model/list", Recorded.refusal("model/list", "nope")] + Self.refusedAccountReads())
        #expect(await probe(rig) == nil)
        try rig.fake.enqueue(["#request initialize", "#exit 3"])
        #expect(await probe(rig) == nil)
        rig.expectEveryLaunchGone()
    }

    /// Each part stands alone: a refused catalog still reports the plan and usage, refused account reads still the
    /// catalog (a plan that couldn't be read isn't "no plan").
    @Test(.timeLimit(.minutes(1)))
    func aProbeKeepsWhatItCouldRead() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request model/list", Recorded.refusal("model/list", "nope")] + Self.accountReads(plan: "pro", used: 60))
        let noModels = try #require(await probe(rig))
        #expect(noModels.models.isEmpty)
        #expect(noModels.plan == "pro" && noModels.planRead)
        #expect(noModels.usage?.fiveHour?.utilization == 0.6)

        try rig.fake.enqueue(try Recorded.preamble() + [
            "#request model/list", Recorded.answer("model/list", Recorded.page([Self.visibleModel])),
        ] + Self.refusedAccountReads())
        let modelsOnly = try #require(await probe(rig))
        #expect(modelsOnly.models.map(\.value) == ["gpt-x"])
        #expect(modelsOnly.plan == nil && !modelsOnly.planRead)
        #expect(modelsOnly.usage == nil)

        // Signed out: no plan read (a stored one stays), no usage.
        try rig.fake.enqueue(try Recorded.preamble() + [
            "#request model/list", Recorded.answer("model/list", Recorded.page([Self.visibleModel])),
            "#request account/read", Recorded.answer("account/read", try CodexAccountClientTests.object(#"{"account":null}"#)),
            "#request account/rateLimits/read", Recorded.refusal("account/rateLimits/read", "not signed in"),
        ])
        let signedOut = try #require(await probe(rig))
        #expect(signedOut.plan == nil && !signedOut.planRead, "a signed-out account keeps the plan it had")
        #expect(signedOut.usage == nil)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbeListingNoVisibleModelAndNoAccountIsNilAndRecordsNothing() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let hidden: JSONValue = .object(["id": .string("secret"), "model": .string("secret"), "displayName": .string("Secret"), "hidden": .bool(true)])
        let empty = try Recorded.preamble() + ["#request model/list", Recorded.answer("model/list", Recorded.page([hidden]))] + Self.refusedAccountReads()
        try rig.fake.enqueue(empty)
        try rig.fake.enqueue(empty)
        #expect(await probe(rig) == nil)
        let cache = RecordingHostCache()
        await prober(rig, accounts: try await accounts(rig), cache: cache).probeAll()
        #expect(await cache.catalogRecords.isEmpty, "a stored catalog is never replaced with nothing")
        #expect(await cache.plans.isEmpty)
        #expect(await cache.usage.isEmpty)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aProbeThatTimesOutIsNilAndItsProcessIsKilled() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request model/list", "#hang"])
        let started = ContinuousClock.now
        #expect(await probe(rig, timeout: .milliseconds(300)) == nil)
        #expect(ContinuousClock.now - started < .seconds(28))
        rig.expectEveryLaunchGone()
    }

    // MARK: The Codex prober

    func prober(_ rig: Rig, accounts: AccountStore, cache: any HostCaching) -> CatalogProber {
        let fake = rig.fake
        let base = ["PATH": "/usr/bin:/bin", "HOME": rig.temp.url.path]
        // As the daemon makes it: a sibling of the accounts provider's prober.
        return CatalogProber(
            enabled: true, timeout: .seconds(10), registry: rig.registry, accounts: accounts, hostCache: cache,
            config: {
                var config = CatalogProbeTests.emptyConfig
                config.codexBinaryPath = fake.executable.path
                config.env = fake.environment
                return config
            },
            environment: { base }, home: rig.temp.url, now: { ManagerFixture.now }
        ).sibling(probing: rig.provider, scope: .everyAccountWhileAvailable)
    }

    func accounts(_ rig: Rig) async throws -> AccountStore {
        let claudeHome = rig.temp.url.appending(path: "claude-home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: claudeHome, withIntermediateDirectories: true)
        let store = AccountStore(
            root: rig.temp.url.appending(path: "accounts", directoryHint: .isDirectory),
            sharedClaudeDirectory: claudeHome, sharedClaudeJSON: rig.temp.url.appending(path: "claude.json"), sharedCodexDirectory: rig.temp.url.appending(path: "codex-home", directoryHint: .isDirectory)
        )
        try await store.load()
        return store
    }

    static let visibleModel: JSONValue = .object([
        "id": .string("gpt-x"), "model": .string("gpt-x"), "displayName": .string("GPT X"), "hidden": .bool(false), "isDefault": .bool(true),
    ])

    /// `account/read` signed in on `plan`, then `account/rateLimits/read` with a five-hour window `used` percent full.
    static func accountReads(plan: String = "plus", used: Int = 4) throws -> [String] {
        [
            "#request account/read",
            Recorded.answer("account/read", try CodexAccountClientTests.object(
                #"{"account":{"type":"chatgpt","email":"w@example.com","planType":"\#(plan)"},"requiresOpenaiAuth":true}"#
            )),
            "#request account/rateLimits/read",
            Recorded.answer("account/rateLimits/read", try CodexAccountClientTests.object(
                #"{"rateLimits":{"primary":{"usedPercent":\#(used),"windowDurationMins":300}}}"#
            )),
        ]
    }

    static func refusedAccountReads() -> [String] {
        [
            "#request account/read", Recorded.refusal("account/read", "nope"),
            "#request account/rateLimits/read", Recorded.refusal("account/rateLimits/read", "nope"),
        ]
    }

    /// One stored account's probe: its plan and usage, and one model.
    static func accountProbe(plan: String, used: Int) throws -> [String] {
        try Recorded.preamble() + [
            "#request model/list", Recorded.answer("model/list", Recorded.page([visibleModel])),
        ] + accountReads(plan: plan, used: used)
    }

    @Test(.timeLimit(.minutes(1)))
    func theCodexProberProbesTheDefaultThenEachCodexAccount() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        let work = try await accounts.create(label: "Codex work", provider: .codex)
        _ = try await accounts.create(label: "Claude work")
        let stale = try await accounts.create(label: "Codex old", provider: .codex)
        _ = try await accounts.update(stale.id) { $0.needsReauth = true }
        let cache = RecordingHostCache()
        try rig.fake.enqueue(fixture: "catalog")
        try rig.fake.enqueue(try Self.accountProbe(plan: "pro", used: 60))
        let prober = prober(rig, accounts: accounts, cache: cache)
        await prober.probeAll()

        #expect(rig.fake.launchPIDs().count == 2, "the default, then the Codex account; never Claude's or one needing a sign-in")
        let workHome = await accounts.credentialDirectory(work.id).path
        #expect(rig.fake.launchCodexHomes() == [nil, workHome])
        let records = await cache.catalogRecords
        #expect(records.map(\.provider) == [.codex], "the catalog once, from the default account")
        #expect(records.first?.models.count == 8)
        let codexSystem = Account.systemID(for: .codex)
        let plans = await cache.plans
        #expect(plans.map(\.account) == [codexSystem, work.id])
        #expect(plans.map(\.plan) == ["plus", "pro"])
        let usage = await cache.usage
        #expect(usage.map(\.account) == [codexSystem, work.id])
        #expect(usage.first?.fiveHour == UsageWindow(utilization: 0.04, resetsAt: Date(timeIntervalSince1970: 1_793_497_394), durationMinutes: 300))
        #expect(usage.first?.sevenDay?.durationMinutes == 10_080)
        #expect(usage.last?.fiveHour?.utilization == 0.6)
        #expect(!plans.contains { $0.account == Account.defaultID } && !usage.contains { $0.account == Account.defaultID }, "Claude's default is never touched")
        #expect(await cache.commandRecords.isEmpty)
        #expect(await cache.detailRecords.isEmpty, "Codex lists no slash commands, so no details either")
        #expect(await !prober.probe("x"))
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func theCodexProberProbesACodexAccountAfterItsSignInButNeverAClaudeOne() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        let work = try await accounts.create(label: "Codex work", provider: .codex)
        let claude = try await accounts.create(label: "Claude work")
        let cache = RecordingHostCache()
        try rig.fake.enqueue(try Self.accountProbe(plan: "pro", used: 10))
        let prober = prober(rig, accounts: accounts, cache: cache)
        #expect(await !prober.probe(claude.id))
        #expect(rig.fake.launchPIDs().isEmpty)
        #expect(await prober.probe(work.id))
        #expect(await cache.plans.map(\.account) == [work.id])
        #expect(await cache.usage.map(\.account) == [work.id])
        // No catalog stored yet: the stored account's is taken.
        #expect(await cache.catalogRecords.map(\.provider) == [.codex])
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func theCodexProberSkipsAnUnavailableCodex() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.withoutAppServer()
        let cache = RecordingHostCache()
        await prober(rig, accounts: try await accounts(rig), cache: cache).probeAll()
        #expect(rig.fake.launchPIDs().isEmpty)
        #expect(await cache.catalogRecords.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedCodexProbeLeavesTheCatalogUntouched() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Recorded.preamble() + ["#request model/list", Recorded.refusal("model/list", "nope")] + Self.refusedAccountReads())
        let cache = RecordingHostCache()
        await prober(rig, accounts: try await accounts(rig), cache: cache).probeAll()
        #expect(await cache.catalogRecords.isEmpty)
        #expect(await cache.plans.isEmpty)
        #expect(await cache.usage.isEmpty)
    }

    // MARK: Periodic usage refresh (#275)

    func refreshProber(
        _ rig: Rig, accounts: AccountStore, cache: any HostCaching, enabled: Bool = true, interval: Duration? = nil
    ) -> CatalogProber {
        let fake = rig.fake
        let base = ["PATH": "/usr/bin:/bin", "HOME": rig.temp.url.path]
        return CatalogProber(
            enabled: enabled, timeout: .seconds(10), registry: rig.registry, accounts: accounts, hostCache: cache,
            config: {
                var config = CatalogProbeTests.emptyConfig
                config.codexBinaryPath = fake.executable.path
                config.env = fake.environment
                return config
            },
            environment: { base }, home: rig.temp.url, now: { ManagerFixture.now }
        ).sibling(probing: rig.provider, scope: .everyAccountWhileAvailable, usageRefreshInterval: interval)
    }

    /// Polls until `condition` holds (deterministic wait; the test's time limit bounds it).
    func waitUntil(_ condition: () async -> Bool) async {
        while !(await condition()) { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func aUsageRefreshPassRecordsCodexUsageForDefaultAndStoredCodexAccountsOnly() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        let work = try await accounts.create(label: "Codex work", provider: .codex)
        _ = try await accounts.create(label: "Claude work")
        let cache = RecordingHostCache()
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 20))
        try rig.fake.enqueue(try Self.accountProbe(plan: "pro", used: 70))
        await refreshProber(rig, accounts: accounts, cache: cache).refreshUsageNow()
        #expect(rig.fake.launchPIDs().count == 2, "never Claude's account")
        let usage = await cache.usage
        #expect(usage.map(\.account) == [Account.systemID(for: .codex), work.id])
        #expect(usage.map { $0.fiveHour?.utilization } == [0.2, 0.7])
        #expect(await cache.plans.map(\.plan) == ["plus", "pro"])
        #expect(!usage.contains { $0.account == Account.defaultID })
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aUsageRefreshPassSkipsAnAccountNeedingSignInAndKeepsTheCatalog() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        let stale = try await accounts.create(label: "Codex old", provider: .codex)
        _ = try await accounts.update(stale.id) { $0.needsReauth = true }
        let cache = RecordingHostCache()
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 20))
        await refreshProber(rig, accounts: accounts, cache: cache).refreshUsageNow()
        #expect(rig.fake.launchPIDs().count == 1)
        #expect(await cache.usage.map(\.account) == [Account.systemID(for: .codex)])
        #expect(await cache.catalogRecords.isEmpty, "usage only: no catalog")
        #expect(await cache.commandRecords.isEmpty)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailingProbeDoesNotStopLaterAccountsOrTheNextPass() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        let work = try await accounts.create(label: "Codex work", provider: .codex)
        let cache = RecordingHostCache()
        let prober = refreshProber(rig, accounts: accounts, cache: cache)
        try rig.fake.enqueue(["#request initialize", "#exit 3"])
        try rig.fake.enqueue(try Self.accountProbe(plan: "pro", used: 50))
        await prober.refreshUsageNow()
        #expect(await cache.usage.map(\.account) == [work.id], "the default failed, the stored one went on")
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 30))
        try rig.fake.enqueue(try Self.accountProbe(plan: "pro", used: 55))
        await prober.refreshUsageNow()
        #expect(await cache.usage.count == 3)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func theRefreshLoopRepeatsAndStopsAtShutdown() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        for used in [10, 20, 30, 40, 50] { try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: used)) }
        let prober = refreshProber(rig, accounts: try await accounts(rig), cache: cache, interval: .milliseconds(20))
        await prober.startAtLaunch()
        await waitUntil { await cache.usage.count >= 3 }
        await prober.shutdown()
        let launched = rig.fake.launchPIDs().count
        let recorded = await cache.usage.count
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.fake.launchPIDs().count == launched, "no probe after shutdown")
        #expect(await cache.usage.count == recorded)
        #expect(await cache.catalogRecords.count == 1, "only the startup pass records the catalog")
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func aDisabledProberRunsNoRefreshLoop() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let cache = RecordingHostCache()
        try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 10))
        let prober = refreshProber(rig, accounts: try await accounts(rig), cache: cache, enabled: false, interval: .milliseconds(10))
        await prober.startAtLaunch()
        try await Task.sleep(for: .milliseconds(200))
        #expect(rig.fake.launchPIDs().isEmpty)
        #expect(await cache.usage.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aUsageRefreshPassProbesAtMostSixteenStoredAccounts() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let accounts = try await accounts(rig)
        for index in 0..<18 { _ = try await accounts.create(label: "Codex \(index)", provider: .codex) }
        let cache = RecordingHostCache()
        for _ in 0..<(1 + CatalogProber.maxStoredAccounts) { try rig.fake.enqueue(try Self.accountProbe(plan: "plus", used: 5)) }
        await refreshProber(rig, accounts: accounts, cache: cache).refreshUsageNow()
        #expect(rig.fake.launchPIDs().count == 1 + CatalogProber.maxStoredAccounts)
        #expect(await cache.usage.count == 1 + CatalogProber.maxStoredAccounts)
        rig.expectEveryLaunchGone()
    }
}
