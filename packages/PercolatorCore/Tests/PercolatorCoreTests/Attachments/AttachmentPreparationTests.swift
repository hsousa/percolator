import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct AttachmentPreparationTests {
    /// A blocked preparation (a synchronous wait inside the step, like a long ImageIO encode) must not hold the supervisor:
    /// another agent call answers while it is stuck. Were `prepare` run on the actor, `queue(of:in:)` would hang here.
    @Test func aSlowPreparationDoesNotStallTheSupervisor() async throws {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let f = try await ManagerFixture.make(recordTurns: true, attachmentPrepareHook: { entered.signal(); release.wait() })
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        let location = try f.attachmentStore.location(project: session.projectID, agent: agent)
        let upload = try f.attachmentStore.makeUploadFile(in: location)
        try Data("x".utf8).write(to: upload)
        let info = try await f.attachmentStore.commit(upload: upload, in: location, id: AttachmentID(hashing: Data("x".utf8)), name: "x.txt",
                                                      mimeType: "text/plain", kind: .file, size: 1)
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        let prompt = Task { try await f.manager.prompt(AgentPromptParams(agentID: agent, text: "[File #1]", attachments: [PromptAttachment(number: 1, id: info.id)])) }
        await withCheckedContinuation { continuation in DispatchQueue.global().async { entered.wait(); continuation.resume() } }
        // The step is blocked now; the supervisor still answers.
        #expect(await f.agents.queue(of: agent, in: session).isEmpty)
        #expect(await !f.agents.isInTurn(agent))
        release.signal()
        try await prompt.value
        let fake = f.fake
        #expect(try await fake.waitForStdinLine(containing: #""type":"user""#) != nil)
    }

    @Test func preparationLeavesFilesAloneForEveryProvider() async {
        let file = ResolvedAttachment(number: 1, info: AttachmentInfo(id: AttachmentID(hashing: Data()), name: "a.log", kind: .file, mimeType: "text/plain", size: 0),
                                      path: URL(fileURLWithPath: "/a.log"))
        for provider in [ClaudeProvider() as any AgentProvider, CodexProvider()] {
            #expect(await AgentSupervisor.prepare([file], provider: provider, hook: nil) == [file])
        }
    }

    @Test func aPromptWithoutAttachmentsSkipsPreparation() async throws {
        let calls = Mutex(0)
        let f = try await ManagerFixture.make(recordTurns: true, attachmentPrepareHook: { calls.withLock { $0 += 1 } })
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "plain"))
        #expect(calls.withLock { $0 } == 0)
    }

    @Test func aMalformedSentHashesFieldLosesOnlyTheAliases() throws {
        let id = AttachmentID(hashing: Data("a".utf8))
        let line = #"{"id":"\#(id)","name":"a.png","kind":"image","mimeType":"image/png","size":1,"uploadedAt":"2026-11-03T10:00:00Z","sentHashes":5}"#
        let entry = try PercolatorJSON.decoder().decode(AttachmentIndexEntry.self, from: Data(line.utf8))
        #expect(entry.id == id && entry.sentHashes == nil)
        let good = #"{"id":"\#(id)","name":"a.png","kind":"image","mimeType":"image/png","size":1,"uploadedAt":"2026-11-03T10:00:00Z","sentHashes":["\#(id)","nope"]}"#
        #expect(try PercolatorJSON.decoder().decode(AttachmentIndexEntry.self, from: Data(good.utf8)).sentHashes == [id])
    }

    @Test func theNewestEightSentHashesAreKeptOnRead() throws {
        let ids = (0..<10).map { AttachmentID(hashing: Data([UInt8($0)])) }
        let list = ids.map { "\"\($0)\"" }.joined(separator: ",")
        let line = #"{"id":"\#(ids[0])","name":"a.png","kind":"image","mimeType":"image/png","size":1,"uploadedAt":"2026-11-03T10:00:00Z","sentHashes":[\#(list)]}"#
        #expect(try PercolatorJSON.decoder().decode(AttachmentIndexEntry.self, from: Data(line.utf8)).sentHashes == Array(ids.suffix(8)))
    }
}
