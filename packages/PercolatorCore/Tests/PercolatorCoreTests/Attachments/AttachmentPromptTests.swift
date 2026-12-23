import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct AttachmentPromptTests {
    struct Rig {
        let f: ManagerFixture
        let session: Session
        var agent: AgentID { session.agents[0].id }
        let location: AttachmentLocation

        static func make() async throws -> Rig {
            let f = try await ManagerFixture.make(recordTurns: true)
            let session = try await f.rootSession()
            return Rig(f: f, session: session, location: try f.attachmentStore.location(project: session.projectID, agent: session.agents[0].id))
        }

        func put(_ text: String, kind: AttachmentKind = .file) async throws -> AttachmentInfo {
            let data = Data(text.utf8)
            let upload = try f.attachmentStore.makeUploadFile(in: location)
            try data.write(to: upload)
            return try await f.attachmentStore.commit(upload: upload, in: location, id: AttachmentID(hashing: data), name: "\(text).txt",
                                                      mimeType: "text/plain", kind: kind, size: Int64(data.count))
        }

        func sentAt(_ id: AttachmentID) -> Date? {
            guard case .entries(let entries) = AttachmentIndex.load(location.directory) else { return nil }
            return entries[id]?.sentAt
        }

        func prompt(_ text: String, _ attachments: [PromptAttachment]) async throws {
            try await f.manager.prompt(AgentPromptParams(agentID: agent, text: text, attachments: attachments))
        }

        /// A turn that stays running until the test ends.
        func startHangingTurn() async throws {
            try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text("partial"), "#hang"])
            try await prompt("long", [])
        }

        var queueLog: PromptQueueLog {
            f.queueLog(session)
        }
    }

    static func userMessage(_ events: inout AsyncStream<AgentStreamEvent>.Iterator) async -> UserMessage? {
        while let streamed = await events.next() { if case .userMessage(let message) = streamed.event { return message } }
        return nil
    }

    static func queue(_ events: inout AsyncStream<AgentStreamEvent>.Iterator) async -> PromptQueue? {
        while let streamed = await events.next() { if case .queueChanged(let queue) = streamed.event { return queue } }
        return nil
    }

    @Test func validationRefusesTooManyDuplicateZeroAndEmpty() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let info = try await rig.put("a")
        let cases: [(String, [PromptAttachment])] = [
            ("x", (1...21).map { PromptAttachment(number: $0, id: info.id) }),
            ("x", [PromptAttachment(number: 1, id: info.id), PromptAttachment(number: 1, id: info.id)]),
            ("x", [PromptAttachment(number: 0, id: info.id)]),
            ("  ", []),
        ]
        for (text, attachments) in cases {
            let error = await #expect(throws: ProtocolError.self) { try await rig.prompt(text, attachments) }
            #expect(error?.code == .invalidRequest)
        }
        #expect(rig.f.fake.userLines().isEmpty)
        #expect(rig.queueLog.read(rig.agent).isEmpty)
        #expect(rig.sentAt(info.id) == nil)
    }

    @Test func anUnknownIdIsAttachmentNotFoundAndNothingIsSentOrQueued() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let unknown = PromptAttachment(number: 1, id: AttachmentID(hashing: Data("never".utf8)))
        let idle = await #expect(throws: ProtocolError.self) { try await rig.prompt("x", [unknown]) }
        #expect(idle?.code == .attachmentNotFound)
        #expect(rig.f.fake.userLines().isEmpty)
        try await rig.startHangingTurn()
        let busy = await #expect(throws: ProtocolError.self) { try await rig.prompt("x", [unknown]) }
        #expect(busy?.code == .attachmentNotFound)
        #expect(rig.queueLog.read(rig.agent).isEmpty)
    }

    @Test func emptyTextWithAnAttachmentStartsATurnPublishesItsInfoAndMarksItSent() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let info = try await rig.put("doc")
        let (_, stream) = try await rig.f.agents.subscribe(rig.agent)
        var events = stream.makeAsyncIterator()
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        try await rig.prompt("", [PromptAttachment(number: 1, id: info.id)])
        let message = await Self.userMessage(&events)
        #expect(message?.text == "[File #1]")
        #expect(message?.attachments == [PromptAttachment(number: 1, id: info.id, info: info)])
        #expect(rig.sentAt(info.id) != nil)
        // Sent entries survive any sweep.
        let later = AttachmentStore(paths: rig.f.paths, host: ManagerFixture.host, now: { Date().addingTimeInterval(30 * 24 * 3600) })
        await later.sweep()
        #expect(await later.info(info.id, in: rig.location) == info)
    }

    @Test func aQueuedPromptKeepsItsInfosStaysUnsentAndIsPersisted() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let info = try await rig.put("queued")
        let (_, stream) = try await rig.f.agents.subscribe(rig.agent)
        var events = stream.makeAsyncIterator()
        try await rig.startHangingTurn()
        try await rig.prompt("later [File #1]", [PromptAttachment(number: 1, id: info.id)])
        var queue = await Self.queue(&events)
        while queue?.items.isEmpty == true { queue = await Self.queue(&events) }
        let expected = [PromptAttachment(number: 1, id: info.id, info: info)]
        #expect(queue?.items.first?.attachments == expected)
        #expect(rig.sentAt(info.id) == nil)
        // What a restarted daemon reads back, and what keeps a queued id from the sweep.
        #expect(rig.queueLog.read(rig.agent).items.first?.attachments == expected)
        let database = rig.f.database
        let later = AttachmentStore(
            paths: rig.f.paths, host: ManagerFixture.host, now: { Date().addingTimeInterval(8 * 24 * 3600) },
            queued: { try? PromptQueueLog.attachments(queuedFor: $0, in: database) }
        )
        await later.sweep()
        #expect(await later.info(info.id, in: rig.location) == info)
        // Taking it for Edit hands back the attachments; still unsent.
        let id = try #require(queue?.items.first?.id)
        let taken = try await rig.f.manager.queueTake(QueuedPromptTarget(agentID: rig.agent, id: id))
        #expect(taken == QueueTaken(text: "later [File #1]", attachments: expected))
        #expect(rig.sentAt(info.id) == nil)
    }

    /// The stored file and its on-disk `index.json` entry are both still there (read past the store's cache).
    private static func expectKeptOnDisk(_ rig: Rig, _ info: AttachmentInfo, sourceLocation: SourceLocation = #_sourceLocation) {
        let file = AttachmentIndex.file(info.id, name: info.name, in: rig.location.directory)
        #expect(FileManager.default.fileExists(atPath: file.path), sourceLocation: sourceLocation)
        guard case .entries(let entries) = AttachmentIndex.load(rig.location.directory) else {
            Issue.record("index.json unreadable", sourceLocation: sourceLocation)
            return
        }
        #expect(entries[info.id]?.info == info, sourceLocation: sourceLocation)
    }

    @Test func clearKeepsTheStore() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let info = try await rig.put("kept")
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        try await rig.prompt("[File #1]", [PromptAttachment(number: 1, id: info.id)])
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        let cleared = try await rig.f.manager.clearAgent(AgentTarget(agentID: rig.agent))
        #expect(cleared.conversationID == nil)
        Self.expectKeptOnDisk(rig, info)
        #expect(await rig.f.attachmentStore.info(info.id, in: rig.location) == info)
    }

    @Test func archiveKeepsTheStore() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let sent = try await rig.put("sent")
        let unsent = try await rig.put("unsent")
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        try await rig.prompt("[File #1]", [PromptAttachment(number: 1, id: sent.id)])
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        let archived = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: false, force: true))
        #expect(archived.status == .archived)
        Self.expectKeptOnDisk(rig, sent)
        Self.expectKeptOnDisk(rig, unsent)
    }

    @Test func aQueuedPromptWhoseAttachmentVanishedFailsDispatchAndGoesBack() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let info = try await rig.put("gone")
        let (_, stream) = try await rig.f.agents.subscribe(rig.agent)
        var events = stream.makeAsyncIterator()
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), "#waitfile r1", FakeLine.text("one"), FakeLine.result("one")])
        try await rig.prompt("first", [])
        try await rig.prompt("[File #1]", [PromptAttachment(number: 1, id: info.id)])
        // The entry disappears under the queue (hand-deleted state): the dispatch at the turn's end can't resolve it.
        try FileManager.default.removeItem(at: rig.location.directory.appending(path: info.id.rawValue))
        try rig.f.fake.touch("r1") // the first turn ends; its settle dispatches the queued head
        var paused: PromptQueue?
        var notice: AgentNotice?
        while paused == nil || notice == nil, let streamed = await events.next() {
            switch streamed.event {
            case .queueChanged(let queue) where queue.paused: paused = queue
            case .notice(let found): notice = found
            default: break
            }
        }
        #expect(paused?.items.first?.attachments?.first?.id == info.id)
        #expect(notice?.level == .warning)
        #expect(notice?.text == "A queued message can't be sent: attachment #1 is no longer available. Edit or remove it.")
    }

    @Test func aStartRefusedBeforeTheRunnerLeavesTheAttachmentUnsent() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let info = try await rig.put("refused")
        try await rig.f.store.updateSession(rig.session.id) { $0.agents[0].accountID = "gone" }
        let error = await #expect(throws: ProtocolError.self) { try await rig.prompt("[File #1]", [PromptAttachment(number: 1, id: info.id)]) }
        #expect(error?.code == .accountUnavailable)
        #expect(rig.sentAt(info.id) == nil)
    }

    @Test func aSentMarkIsMadeBeforeTheTurnRunsNotAfter() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let info = try await rig.put("early")
        let directory = rig.location.directory
        let markedAtLaunch = Mutex(false)
        await rig.f.agents.setBeforeLaunchForTesting {
            guard case .entries(let entries) = AttachmentIndex.load(directory) else { return }
            markedAtLaunch.withLock { $0 = entries[info.id]?.sentAt != nil }
        }
        try rig.f.fake.enqueue(["#await", FakeLine.initialize(), "#hang"])
        try await rig.prompt("[File #1]", [PromptAttachment(number: 1, id: info.id)])
        #expect(markedAtLaunch.withLock { $0 })
    }

    @Test func aFailedSentMarkIsLoggedAndTheTurnGoesOn() async throws {
        let rig = try await Rig.make()
        // The index can't be rewritten: the agent's attachment directory is read-only.
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rig.location.directory.path)
            rig.f.temp.remove()
        }
        let info = try await rig.put("unmarked")
        let (_, stream) = try await rig.f.agents.subscribe(rig.agent)
        var events = stream.makeAsyncIterator()
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: rig.location.directory.path)
        try await rig.prompt("[File #1]", [PromptAttachment(number: 1, id: info.id)])
        let message = await Self.userMessage(&events)
        #expect(message?.attachments == [PromptAttachment(number: 1, id: info.id, info: info)])
        #expect(await TerminalProbe.eventually { await !rig.f.agents.isInTurn(rig.agent) })
        #expect(rig.f.fake.userLines().count == 1)
        #expect(rig.sentAt(info.id) == nil)
    }
}
