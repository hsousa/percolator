import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A transcript's `[File #n: <store path>]` becomes a token plus the stored entry, through the supervisor's rebuild and its mirror.
@Suite(.timeLimit(.minutes(1))) struct AttachmentRebuildTests {
    typealias Rig = AttachmentPromptTests.Rig

    /// A stored file whose name holds `]` (stored as `)`), and the transcript line Claude would write for `[File #1]`.
    static func stored(_ rig: Rig) async throws -> (info: AttachmentInfo, line: String) {
        let info = try await rig.put("a]b")
        let path = try #require(await rig.f.attachmentStore.fileURL(info.id, in: rig.location)).path
        #expect(info.name == "a)b.txt")
        return (info, ConversationRebuildTests.user("see [File #1: \(path)]", at: nil))
    }

    static func lastUser(_ conversation: Conversation) -> UserMessage? {
        conversation.items.reversed().compactMap { if case .user(let message) = $0 { message } else { nil } }.first
    }

    @Test func aRebuiltConversationShowsTheTokenAndTheStoredAttachment() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (info, line) = try await Self.stored(rig)
        try await ConversationRebuildTests.install(ConversationRebuildTests.transcript([line]), for: rig.session, in: rig.f)
        let (snapshot, _) = try await rig.f.agents.subscribe(rig.agent)
        let message = try #require(Self.lastUser(snapshot.conversation))
        #expect(message.text == "see [File #1]")
        #expect(message.attachments == [PromptAttachment(number: 1, id: info.id, info: info)])
    }

    @Test func aMirroredUserLineIsResolvedToo() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (info, line) = try await Self.stored(rig)
        try await ConversationRebuildTests.install(
            ConversationRebuildTests.transcript([ConversationRebuildTests.user("hello", at: nil)]), for: rig.session, in: rig.f
        )
        let session = try #require(await rig.f.store.session(rig.session.id))
        let project = try #require(await rig.f.store.project(session.projectID))
        await rig.f.agents.startMirroring(rig.agent, in: session, project: project)
        #expect(await rig.f.agents.conversation(of: rig.agent).items.count == 1)
        let handle = try FileHandle(forWritingTo: rig.f.transcriptURL(for: ConversationRebuildTests.conversationID))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((line + "\n").utf8))
        try handle.close()
        for _ in 0 ..< 500 where await rig.f.agents.conversation(of: rig.agent).items.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        let message = try #require(Self.lastUser(await rig.f.agents.conversation(of: rig.agent)))
        #expect(message.text == "see [File #1]")
        #expect(message.attachments == [PromptAttachment(number: 1, id: info.id, info: info)])
        await rig.f.agents.stopMirroring(rig.agent)
    }
}
