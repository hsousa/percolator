import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A transcript's `[File #n: <store path>]` becomes a token plus the stored entry, through the supervisor's rebuild.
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
}
