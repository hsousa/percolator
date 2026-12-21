import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Messages into a running Claude turn (#1512), end to end: `agent.prompt` with `delivery: .now` to the queue, the row and
/// the quick reply. The scenarios' lines are the ones Claude Code 2.1.353 prints.
@Suite(.timeLimit(.minutes(1))) struct MidTurnDeliveryTests {
    struct Rig {
        let f: ManagerFixture
        let session: Session
        var agent: AgentID { session.agents[0].id }

        static func make(_ steps: [String], recordConversations: Bool = false, clock: any Clock<Duration> = ContinuousClock()) async throws -> Rig {
            let f = try await ManagerFixture.make(recordTurns: true, agentClock: clock, recordConversations: recordConversations)
            try f.fake.enqueue(steps)
            return Rig(f: f, session: try await f.rootSession())
        }

        func send(_ text: String, _ delivery: PromptDelivery? = .now, attachments: [PromptAttachment] = []) async throws {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: text, attachments: attachments, delivery: delivery))
        }

        /// Starts the first turn and waits until messages can go into it.
        func startTurn() async throws {
            try await send("one", nil)
            #expect(await f.fake.reached("running"))
            #expect(await waitFor { await runner()?.canDeliver == true })
        }

        func runner() async -> AgentRunner? { await f.agents.existingRunner(agent) }
        func queue() async -> PromptQueue { await f.agents.queue(of: agent, in: session) }
        func stored() -> PromptQueue { f.queueLog(session).read(agent) }
        func target(_ text: String, deliver: Bool? = nil) async throws -> QueuedPromptTarget {
            let item = try #require(await queue().items.first { $0.text == text })
            return QueuedPromptTarget(agentID: agent, id: item.id, deliver: deliver)
        }

        func messages() async -> [UserMessage] {
            await f.agents.conversation(of: agent).items.compactMap { if case .user(let message) = $0 { message } else { nil } }
        }

        func sent() -> [String] {
            f.fake.userLines().compactMap { line in
                (try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)))?["message"]?["content"]?.stringValue
            }
        }

        func requests(_ subtype: String) -> Int { f.fake.stdinLines().count { $0.contains(#""subtype":"\#(subtype)""#) } }

        func finish() async {
            await f.agents.setTurnSettledHandler(nil)
            await f.agents.stop([agent])
            f.temp.remove()
        }
    }

    static let capable = #"#control {"capabilities":["quick_reply_v1"],"models":[],"current_permission_mode":"default"}"#
    static let started = #"{"type":"command_lifecycle","command_uuid":"@PROMPT@","state":"started","session_id":"s"}"#
    static func quickReply(_ text: String) -> String { #"{"type":"system","subtype":"quick_reply","message_uuid":"@PROMPT@","text":"\#(text)"}"# }

    /// A turn that runs a command until the scenario goes on: `running` is touched once it does.
    static func running(_ rest: [String], capable: Bool = true) -> [String] {
        (capable ? [Self.capable] : []) + ["#await", FakeLine.initialize(), FakeLine.toolUse(id: "t1", command: "make"), "#touch running"] + rest
    }

    @Test func aMessageReachesTheTurnWithItsQuickReplyAndStaysOneTurn() async throws {
        let r = try await Rig.make(Self.running([
            "#await", Self.quickReply("Halfway."), "#waitfile read", FakeLine.toolResult(toolUseID: "t1", content: "ok"), Self.started,
            "#waitfile end", FakeLine.text("done", messageID: "msg_2"), FakeLine.absorbedResult("done"), "#hang",
        ]))
        try await r.startTurn()
        try await r.send("later", .afterTurn)
        try await r.send("how far?")
        #expect(await waitFor { await r.queue().items.first?.quickReply == "Halfway." })
        // Past the one that waits, and still in the stored queue.
        #expect(await r.queue().items.map(\.text) == ["how far?", "later"])
        #expect(await r.queue().items.map(\.isDelivered) == [true, false])
        #expect(r.stored().items.map(\.text) == ["how far?", "later"])
        #expect(r.sent() == ["one", "how far?"])
        #expect(await r.messages().map(\.text) == ["one"])
        try r.f.fake.touch("read")
        #expect(await waitFor { await r.queue().items.map(\.text) == ["later"] })
        let message = try #require(await r.messages().last)
        #expect(message.text == "how far?")
        #expect(message.midTurn == true)
        #expect(message.quickReply == "Halfway.")
        #expect(message.sentAt != nil)
        #expect(await r.f.agents.isInTurn(r.agent))
        #expect(r.requests("interrupt") == 0)
        await r.finish()
    }

    @Test func aQuickReplyAfterTheMessageWasReadJoinsItsRowAndIsStored() async throws {
        let r = try await Rig.make(Self.running([
            "#await", Self.started, "#waitfile reply", Self.quickReply("On it."), FakeLine.result("done"), "#hang",
        ]), recordConversations: true)
        try await r.startTurn()
        try await r.send("also this")
        #expect(await waitFor { await r.messages().last?.midTurn == true })
        #expect(await r.messages().last?.quickReply == nil)
        try r.f.fake.touch("reply")
        #expect(await waitFor { await r.messages().last?.quickReply == "On it." })
        #expect(await waitFor { await !r.f.agents.isInTurn(r.agent) })
        await r.f.agents.conversations.sync()
        let stored = await r.f.agents.conversations.conversations(of: r.agent).flatMap(\.conversation.items)
            .compactMap { if case .user(let message) = $0 { message } else { nil } }
        #expect(stored.map(\.text) == ["one", "also this"])
        #expect(stored.last?.quickReply == "On it.")
        #expect(stored.last?.midTurn == true)
        await r.finish()
    }

    @Test func anAttachmentGoesWithTheMessage() async throws {
        let r = try await Rig.make(Self.running(["#await", Self.started, "#hang"]))
        try await r.startTurn()
        let location = try r.f.attachmentStore.location(project: r.session.projectID, agent: r.agent)
        let data = Data("notes".utf8)
        let upload = try r.f.attachmentStore.makeUploadFile(in: location)
        try data.write(to: upload)
        let info = try await r.f.attachmentStore.commit(
            upload: upload, in: location, id: AttachmentID(hashing: data), name: "notes.txt", mimeType: "text/plain", kind: .file, size: Int64(data.count))
        try await r.send("see [File #1]", attachments: [PromptAttachment(number: 1, id: info.id)])
        #expect(await waitFor { await r.messages().last?.midTurn == true })
        #expect(await r.messages().last?.attachments?.map(\.id) == [info.id])
        #expect(r.f.fake.userLines().last?.contains("notes.txt") == true)
        guard case .entries(let entries) = AttachmentIndex.load(location.directory) else { Issue.record("no index"); return }
        #expect(entries[info.id]?.sentAt != nil)
        await r.finish()
    }

    @Test(arguments: [true, false])
    func takingADeliveredMessageBackRecallsIt(cancel: Bool) async throws {
        let r = try await Rig.make(Self.running(["#await", Self.quickReply("Sure."), #"#control {"cancelled":true,"message_uuid":"@PROMPT@"}"#, "#hang"]))
        try await r.startTurn()
        try await r.send("stop there")
        #expect(await waitFor { await r.queue().items.first?.quickReply != nil })
        let target = try await r.target("stop there")
        if cancel { try await r.f.manager.queueCancel(target) } else { #expect(try await r.f.manager.queueTake(target).text == "stop there") }
        #expect(await r.queue().isEmpty)
        #expect(await r.queue().paused == false)
        #expect(r.requests("cancel_async_message") == 1)
        #expect(await r.messages().map(\.text) == ["one"])
        #expect(await r.f.agents.isInTurn(r.agent))
        await r.finish()
    }

    @Test func aMessageTheTurnReadMeanwhileCannotBeTakenBack() async throws {
        let r = try await Rig.make(Self.running(["#await", "#control-silent", Self.started, #"{"type":"control_response","response":{"subtype":"success","request_id":"unused","response":{}}}"#, "#hang"]))
        try await r.startTurn()
        try await r.send("stop there")
        let target = try await r.target("stop there")
        // The recall's answer never comes here, so the row is what says it: the next request finds it read.
        let first = Task { try await r.f.manager.queueCancel(target) }
        #expect(await waitFor { await r.queue().isEmpty })
        await #expect(throws: ProtocolError.self) { try await r.f.manager.queueCancel(target) }
        #expect(await r.messages().last?.text == "stop there")
        await r.finish()
        await #expect(throws: ProtocolError.self) { try await first.value }
    }

    @Test func aRefusedRecallSaysTheAgentAlreadyReadIt() async throws {
        let r = try await Rig.make(Self.running(["#await", #"#control {"cancelled":false,"message_uuid":"@PROMPT@"}"#, Self.started, "#hang"]))
        try await r.startTurn()
        try await r.send("stop there")
        let target = try await r.target("stop there")
        let error = await #expect(throws: ProtocolError.self) { try await r.f.manager.queueTake(target) }
        #expect(error?.code == .invalidRequest)
        #expect(error?.message == "The agent already read this message")
        #expect(await waitFor { await r.messages().last?.text == "stop there" })
        await r.finish()
    }

    @Test func anInterruptBringsUnreadMessagesBackPaused() async throws {
        let r = try await Rig.make(Self.running([
            "#await", Self.quickReply("Sure."), #"#control {"cancelled":true}"#, #"#control {"still_queued":[]}"#, FakeLine.interrupted, "#hang",
        ]))
        try await r.startTurn()
        try await r.send("wait for me")
        #expect(await waitFor { await r.queue().items.first?.quickReply != nil })
        try await r.f.agents.interrupt(r.agent)
        #expect(await waitFor { await !r.f.agents.isInTurn(r.agent) })
        #expect(await waitFor { await r.queue().paused })
        let item = try #require(await r.queue().items.first)
        #expect(item.text == "wait for me")
        #expect(!item.isDelivered)
        #expect(item.quickReply == nil)
        #expect(r.sent() == ["one", "wait for me"])
        await r.finish()
    }

    @Test func interruptAndSendStartsADeliveredMessageAsTheNextTurn() async throws {
        let r = try await Rig.make(Self.running([
            "#await", #"#control {"cancelled":true}"#, #"#control {"still_queued":[]}"#, FakeLine.interrupted,
            "#await", FakeLine.initialize(), "#hang",
        ]))
        try await r.startTurn()
        try await r.send("now")
        #expect(await waitFor { r.sent().count == 2 })
        try await r.f.manager.queueSendNow(try await r.target("now"))
        #expect(await waitFor { r.sent() == ["one", "now", "now"] })
        #expect(await waitFor { await r.messages().map(\.text) == ["one", "now"] })
        #expect(await r.messages().last?.midTurn == nil)
        #expect(await r.queue() == PromptQueue())
        await r.finish()
    }

    /// Claude runs a message its turn ended without reading, unasked: a turn of its own, held before anything queued goes.
    @Test func aMessageUnreadAtTheTurnsEndStartsTheProvidersOwnTurn() async throws {
        let r = try await Rig.make(Self.running([
            "#await", FakeLine.result("one"), "#waitfile own", Self.started, FakeLine.initialize(), "#touch owned", "#waitfile end",
            FakeLine.text("two", messageID: "msg_2"), FakeLine.absorbedResult("two"),
            "#await", FakeLine.text("three", messageID: "msg_3"), FakeLine.result("three"), "#hang",
        ]))
        try await r.startTurn()
        try await r.send("later", .afterTurn)
        try await r.send("missed it")
        #expect(await waitFor { await r.runner()?.awaitsUnreadTurn == true })
        #expect(r.sent() == ["one", "missed it"])
        try r.f.fake.touch("own")
        #expect(await r.f.fake.reached("owned"))
        #expect(await waitFor { await r.messages().last?.text == "missed it" })
        #expect(await r.messages().last?.midTurn == nil)
        #expect(await waitFor { await r.f.store.session(r.session.id)?.agents.first?.turn == .running })
        #expect(r.sent() == ["one", "missed it"])
        try r.f.fake.touch("end")
        #expect(await waitFor { r.sent() == ["one", "missed it", "later"] })
        #expect(await waitFor { await r.queue().isEmpty })
        await r.finish()
    }

    @Test func aTurnTheProviderNeverStartsGivesTheMessageBack() async throws {
        let clock = ManualClock()
        let r = try await Rig.make(Self.running(["#await", FakeLine.result("one"), #"#control {"cancelled":true}"#, "#hang"]), clock: clock)
        try await r.startTurn()
        try await r.send("missed it")
        #expect(await waitFor { await r.runner()?.awaitsUnreadTurn == true })
        #expect(await waitFor {
            clock.advance(by: AgentRunner.unreadTurnGrace)
            return await !r.f.agents.isInTurn(r.agent)
        })
        #expect(await waitFor { await r.queue().paused })
        #expect(await r.queue().items.map(\.text) == ["missed it"])
        #expect(await r.queue().items.first?.isDelivered == false)
        #expect(r.sent() == ["one", "missed it"])
        await r.finish()
    }

    @Test func aCrashGivesTheMessageBackPaused() async throws {
        let r = try await Rig.make(Self.running(["#await", "#exit 3"]))
        try await r.startTurn()
        try await r.send("wait for me")
        #expect(await waitFor { await !r.f.agents.isInTurn(r.agent) })
        #expect(await waitFor { await r.queue().paused })
        #expect(await r.queue().items.map(\.text) == ["wait for me"])
        #expect(await r.queue().items.first?.isDelivered == false)
        #expect(await r.messages().map(\.text) == ["one"])
        #expect(await waitFor { await r.f.store.session(r.session.id)?.agents.first?.deliversMidTurn == nil })
        await r.finish()
    }

    @Test func aStoredDeliveredMessageLoadsAsWaiting() async throws {
        let r = try await Rig.make([])
        let item = QueuedPrompt(id: "q1", text: "one", queuedAt: ManagerFixture.now, delivered: true, quickReply: "Sure.")
        try r.f.queueLog(r.session).write(PromptQueue(items: [item]), for: r.agent)
        #expect(r.stored() == PromptQueue(items: [QueuedPrompt(id: "q1", text: "one", queuedAt: ManagerFixture.now)], paused: true))
        await r.finish()
    }

    @Test func theAgentSaysWhetherItTakesMessages() async throws {
        let r = try await Rig.make(Self.running(["#hang"]))
        try await r.startTurn()
        #expect(await waitFor { await r.f.store.session(r.session.id)?.agents.first?.deliversMidTurn == true })
        await r.f.agents.stop([r.agent])
        #expect(await waitFor { await r.f.store.session(r.session.id)?.agents.first?.deliversMidTurn == nil })
        await r.finish()
    }

    /// Claude without the capability, an older app (no `delivery`), a chosen `afterTurn`, a slash command: the queue, as before.
    @Test(arguments: [(false, PromptDelivery.now, "two"), (true, nil, "two"), (true, .afterTurn, "two"), (true, .now, "/compact"), (true, .now, "/compact\nkeep the names")])
    func everythingElseQueues(capable: Bool, delivery: PromptDelivery?, text: String) async throws {
        let r = try await Rig.make(Self.running(["#waitfile end", FakeLine.result("one"), "#hang"], capable: capable))
        try await r.send("one", nil)
        #expect(await r.f.fake.reached("running"))
        if capable { #expect(await waitFor { await r.runner()?.canDeliver == true }) }
        try await r.send(text, delivery)
        #expect(await r.queue().items.map(\.text) == [text])
        #expect(await r.queue().items.first?.isDelivered == false)
        #expect(r.sent() == ["one"])
        try r.f.fake.touch("end")
        #expect(await waitFor { r.sent() == ["one", text] })
        await r.finish()
    }

    /// Its file gone since it was queued: it stays queued, unmarked, and its own dispatch tells the person.
    @Test func aMessageWhoseAttachmentVanishedIsNotDelivered() async throws {
        let r = try await Rig.make(Self.running(["#hang"]))
        try await r.startTurn()
        let location = try r.f.attachmentStore.location(project: r.session.projectID, agent: r.agent)
        let data = Data("notes".utf8)
        let upload = try r.f.attachmentStore.makeUploadFile(in: location)
        try data.write(to: upload)
        let info = try await r.f.attachmentStore.commit(
            upload: upload, in: location, id: AttachmentID(hashing: data), name: "notes.txt", mimeType: "text/plain", kind: .file, size: Int64(data.count))
        try await r.send("see [File #1]", .afterTurn, attachments: [PromptAttachment(number: 1, id: info.id)])
        try FileManager.default.removeItem(at: location.directory)
        try await r.f.manager.queueSendNow(try await r.target("see [File #1]", deliver: true))
        #expect(await r.queue().items.map(\.isDelivered) == [false])
        #expect(r.sent() == ["one"])
        await r.finish()
    }

    // MARK: Races

    /// Two clients take the same message back: the provider's one yes counts for both, and the turn is owed nothing.
    @Test func aMessageAskedBackTwiceIsBackOnce() async throws {
        let r = try await Rig.make(Self.running([
            "#await", "#waitfile both", #"#control {"cancelled":true}"#, #"#control {"cancelled":false}"#, "#hang",
        ]))
        try await r.startTurn()
        try await r.send("stop there")
        let target = try await r.target("stop there")
        let manager = r.f.manager
        let first = Task { try await manager.queueCancel(target) }
        let second = Task { try await manager.queueCancel(target) }
        #expect(await waitFor { await r.runner()?.unread.first?.recallIDs.count == 2 })
        try r.f.fake.touch("both")
        var failures: [ProtocolError.Code] = []
        for task in [first, second] {
            do { try await task.value } catch let error as ProtocolError { failures.append(error.code) }
        }
        #expect(failures == [.notFound], "the other took it; the agent read nothing")
        #expect(await r.runner()?.unread.isEmpty == true)
        #expect(await r.queue().isEmpty)
        await r.finish()
    }

    /// Send now while an interrupted turn winds down: nothing can go into it, so its end starts the message.
    @Test func sendNowIntoATurnBeingStoppedStartsNext() async throws {
        let r = try await Rig.make(Self.running([
            #"#control {"still_queued":[]}"#, "#waitfile end", FakeLine.interrupted, "#await", FakeLine.initialize(), "#hang",
        ]))
        try await r.startTurn()
        try await r.send("two", .afterTurn)
        try await r.f.agents.interrupt(r.agent)
        try await r.f.manager.queueSendNow(try await r.target("two", deliver: true))
        #expect(await r.queue().items.first?.isDelivered == false)
        try r.f.fake.touch("end")
        #expect(await waitFor { r.sent() == ["one", "two"] })
        #expect(await waitFor { await r.queue().isEmpty })
        #expect(r.requests("interrupt") == 1)
        await r.finish()
    }

    /// The turn failed: what stopped it may stop the message's own turn too, so it waits for the person.
    @Test func aFailedTurnGivesTheMessageBackPaused() async throws {
        let r = try await Rig.make(Self.running(["#await", FakeLine.errorResult("no"), #"#control {"cancelled":true}"#, "#hang"]))
        try await r.startTurn()
        try await r.send("missed it")
        #expect(await waitFor { await r.queue().paused })
        #expect(await r.queue().items.map(\.text) == ["missed it"])
        #expect(await r.queue().items.first?.isDelivered == false)
        #expect(await waitFor { await !r.f.agents.isInTurn(r.agent) })
        #expect(await r.messages().map(\.text) == ["one"])
        await r.finish()
    }

    /// Output before that turn (one a background task had waiting) shows the provider at work: the wait starts over.
    @Test func workBeforeTheOwedTurnRestartsTheWait() async throws {
        let clock = ManualClock()
        let r = try await Rig.make(Self.running([
            "#await", FakeLine.result("one"), "#waitfile side", FakeLine.text("The build ended.", messageID: "msg_side"),
            "#waitfile own", Self.started, FakeLine.initialize(), "#hang",
        ]), clock: clock)
        try await r.startTurn()
        try await r.send("missed it")
        #expect(await waitFor { await r.runner()?.awaitsUnreadTurn == true })
        clock.advance(by: .seconds(6))
        try r.f.fake.touch("side")
        #expect(await waitFor {
            await r.f.agents.conversation(of: r.agent).items.contains { if case .assistant(let message) = $0 { message.id == "msg_side" } else { false } }
        })
        clock.advance(by: .seconds(6))
        #expect(await staysFalse(for: .milliseconds(100)) { await r.queue().paused })
        #expect(await r.runner()?.awaitsUnreadTurn == true)
        try r.f.fake.touch("own")
        #expect(await waitFor { await r.messages().last?.text == "missed it" })
        await r.finish()
    }

    /// As any new message or Send now: what waited goes on after the turn.
    @Test(arguments: [true, false]) func aDeliveryResumesAPausedQueue(sendNow: Bool) async throws {
        let r = try await Rig.make(Self.running(["#await", "#hang"]))
        try await r.startTurn()
        try await r.send("later", .afterTurn)
        if sendNow { try await r.send("now", .afterTurn) }
        await r.f.agents.setQueuePaused(true, agent: r.agent, in: r.session)
        if sendNow { try await r.f.manager.queueSendNow(try await r.target("now", deliver: true)) } else { try await r.send("now") }
        #expect(await r.queue().items.map(\.isDelivered) == [true, false])
        #expect(await !r.queue().paused)
        await r.finish()
    }

    /// Interrupt and send on a message the turn read just before: the turn goes on, and the person hears why.
    @Test func interruptAndSendOfAReadMessageLeavesTheTurn() async throws {
        let r = try await Rig.make(Self.running(["#await", #"#control {"cancelled":false}"#, Self.started, "#hang"]))
        try await r.startTurn()
        try await r.send("now")
        let target = try await r.target("now")
        let error = await #expect(throws: ProtocolError.self) { try await r.f.manager.queueSendNow(target) }
        #expect(error?.message == "The agent already read this message")
        #expect(await waitFor { await r.messages().last?.text == "now" })
        #expect(r.requests("interrupt") == 0)
        #expect(await r.f.agents.isInTurn(r.agent))
        await r.finish()
    }

    /// Send now again on a message the turn has: nothing to do, and nothing armed for the turn's end.
    @Test func sendNowOfADeliveredMessageChangesNothing() async throws {
        let r = try await Rig.make(Self.running(["#await", "#hang"]))
        try await r.startTurn()
        try await r.send("now")
        try await r.f.manager.queueSendNow(try await r.target("now", deliver: true))
        #expect(await r.queue().items.map(\.isDelivered) == [true])
        #expect(await r.f.manager.sendNowArmed.isEmpty)
        #expect(await waitFor { r.sent() == ["one", "now"] })
        #expect(r.requests("interrupt") == 0)
        await r.finish()
    }

    @Test func aDrainHoldsTheMessage() async throws {
        let r = try await Rig.make(Self.running(["#hang"]))
        try await r.startTurn()
        await r.f.manager.setDraining(true)
        try await r.send("two")
        #expect(await r.queue().items.first?.isDelivered == false)
        #expect(r.sent() == ["one"])
        await r.finish()
    }

    @Test func sendNowDeliversAQueuedMessageWithoutInterrupting() async throws {
        let r = try await Rig.make(Self.running(["#await", "#hang"]))
        try await r.startTurn()
        try await r.send("two", .afterTurn)
        try await r.send("three", .afterTurn)
        try await r.f.manager.queueSendNow(try await r.target("three", deliver: true))
        #expect(await waitFor { r.sent() == ["one", "three"] })
        #expect(await r.queue().items.map(\.text) == ["three", "two"])
        #expect(await r.queue().items.map(\.isDelivered) == [true, false])
        #expect(r.requests("interrupt") == 0)
        await r.finish()
    }

    @Test func sendNowThatCannotDeliverGoesFirstWithoutInterrupting() async throws {
        let r = try await Rig.make(Self.running(["#hang"]))
        try await r.startTurn()
        try await r.send("two", .afterTurn)
        try await r.send("/compact", .afterTurn)
        try await r.f.manager.queueSendNow(try await r.target("/compact", deliver: true))
        #expect(await r.queue().items.map(\.text) == ["/compact", "two"])
        #expect(await r.queue().items.first?.isDelivered == false)
        #expect(r.requests("interrupt") == 0)
        #expect(r.sent() == ["one"])
        await r.finish()
    }
}

/// The provider side of a delivery: what each connection writes and reads.
@Suite(.timeLimit(.minutes(1))) struct DeliveryConnectionTests {
    private static func decode(_ line: String) -> [ProviderOutput] {
        var adapter = ClaudeAdapter()
        return adapter.decode(Data(line.utf8))
    }

    @Test func claudeWritesTheMessageAskingForAQuickReply() throws {
        let connection = ClaudeConnection()
        let turn = TurnRequest(text: "hi", requestID: "r", promptID: "p1", attachments: [])
        let data = try #require(connection.delivery(turn))
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        #expect(json["quick_reply"] == .bool(true))
        #expect(json["uuid"] == .string("p1"))
        #expect(try JSONDecoder().decode(JSONValue.self, from: connection.prompt(turn))["quick_reply"] == nil)
        let recall = try JSONDecoder().decode(JSONValue.self, from: try #require(connection.recall(promptID: "p1", requestID: "r2")))
        #expect(recall["request"] == .object(["subtype": .string("cancel_async_message"), "message_uuid": .string("p1")]))
        #expect(connection.wasRecalled(.object(["cancelled": .bool(true)])))
        #expect(!connection.wasRecalled(.object(["cancelled": .bool(false)])))
        #expect(!connection.wasRecalled(.object([:])))
    }

    @Test(arguments: [
        (#"{"capabilities":["a","quick_reply_v1"]}"#, true), (#"{"capabilities":["quick_reply_v2"]}"#, false),
        (#"{"capabilities":"quick_reply_v1"}"#, false), ("{}", false),
    ])
    func claudeTakesMessagesOnlyWithTheCapability(answer: String, takes: Bool) throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(answer.utf8))
        #expect(ClaudeConnection().takesDeliveries(initialized: json) == takes)
    }

    @Test func aQuickReplyLineDecodesAndAMalformedOneShowsNothing() {
        #expect(Self.decode(#"{"type":"system","subtype":"quick_reply","message_uuid":"m","text":"Yes."}"#) == [.quickReply(QuickReply(messageID: "m", text: "Yes."))])
        #expect(Self.decode(#"{"type":"system","subtype":"quick_reply","text":"Yes."}"#).isEmpty)
        #expect(Self.decode(#"{"type":"system","subtype":"quick_reply","message_uuid":"m","text":"  "}"#).isEmpty)
        let long = String(repeating: "x", count: QuickReply.maxTextBytes * 2)
        guard case .quickReply(let reply)? = Self.decode(#"{"type":"system","subtype":"quick_reply","message_uuid":"m","text":"\#(long)"}"#).first else {
            Issue.record("not decoded"); return
        }
        #expect(reply.text.utf8.count <= QuickReply.maxTextBytes)
    }

    @Test(arguments: ["queued", "completed", "cancelled"])
    func onlyAStartedCommandWasRead(state: String) {
        #expect(Self.decode(#"{"type":"command_lifecycle","command_uuid":"m","state":"\#(state)"}"#).isEmpty)
    }

    @Test func codexKnowsAnUnknownRequestFromARefusedOne() {
        let codex = CodexConnection()
        #expect(codex.takesDeliveries(initialized: .object([:])))
        #expect(codex.delivery(TurnRequest(text: "hi", requestID: "r", promptID: "p", attachments: [])) == nil)
        #expect(codex.recall(promptID: "p", requestID: "r") == nil)
        #expect(!codex.lacksDeliveries(ProviderFailure(message: "no active turn to steer", refused: true)))
        #expect(codex.lacksDeliveries(ProviderFailure(message: "Invalid request: unknown variant `turn/steer`, expected one of `initialize`", refused: true)))
    }
}
