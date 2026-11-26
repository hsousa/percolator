import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore
import UniformTypeIdentifiers

/// A fork (#147) copies the source agent's attachment store to the new agent's and points its transcript at the copy.
@Suite(.timeLimit(.minutes(1))) struct AttachmentForkTests {
    typealias Rig = AttachmentPromptTests.Rig
    static let reply = "msg_fork_point"

    /// A stored image and file, and a transcript whose first turn sent both (the image inline, the file by its path).
    static func installSentAttachments(_ rig: Rig) async throws -> (image: AttachmentInfo, file: AttachmentInfo) {
        let png = rig.f.temp.url.appending(path: "p.png")
        try ImageNormalizerTests.write(ImageNormalizerTests.image(width: 6, height: 6, alpha: false, noise: false), as: .png, to: png)
        let bytes = try Data(contentsOf: png)
        let upload = try rig.f.attachmentStore.makeUploadFile(in: rig.location)
        try bytes.write(to: upload)
        let image = try await rig.f.attachmentStore.commit(upload: upload, in: rig.location, id: AttachmentID(hashing: bytes), name: "p.png",
                                                           mimeType: "image/png", kind: .image, size: Int64(bytes.count))
        let file = try await rig.put("log")
        let filePath = try #require(await rig.f.attachmentStore.fileURL(file.id, in: rig.location)).path
        let block = #"{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(bytes.base64EncodedString())"}}"#
        let user = #"{"type":"user","uuid":"u1","sessionId":"\#(ConversationRebuildTests.conversationID)","message":{"role":"user","content":[{"type":"text","text":"a [Image #1]"},\#(block),{"type":"text","text":" b [File #2: \#(filePath)]"}]}}"#
        let lines = [user, ConversationRebuildTests.assistant("ok", id: reply, at: nil)]
        try await ConversationRebuildTests.install(ConversationRebuildTests.transcript(lines), for: rig.session, in: rig.f)
        return (image, file)
    }

    func fork(_ rig: Rig) async throws -> Session {
        let source = try #require(await rig.f.store.session(rig.session.id))
        return try await rig.f.fork(source, at: Self.reply).session
    }

    func forkedUser(_ rig: Rig, _ fork: Session) async throws -> UserMessage? {
        let (snapshot, _) = try await rig.f.agents.subscribe(fork.agents[0].id)
        return AttachmentRebuildTests.lastUser(snapshot.conversation)
    }

    @Test func aForkedConversationShowsTheSentAttachmentsFromItsOwnStore() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (image, file) = try await Self.installSentAttachments(rig)
        let fork = try await fork(rig)
        let forkLocation = try rig.f.attachmentStore.location(project: fork.projectID, agent: fork.agents[0].id)
        let message = try #require(try await forkedUser(rig, fork))
        #expect(message.text == "a [Image #1] b [File #2]")
        #expect(message.attachments == [PromptAttachment(number: 1, id: image.id, info: image), PromptAttachment(number: 2, id: file.id, info: file)])
        // The fork's transcript names its own copy, which stays when the source's store goes.
        let forkFile = try #require(await rig.f.attachmentStore.fileURL(file.id, in: forkLocation))
        let transcript = try String(contentsOf: rig.f.transcriptURL(for: try #require(fork.agents[0].conversationID)), encoding: .utf8)
        #expect(!transcript.contains(rig.location.directory.path + "/") && !transcript.contains(rig.location.directory.path.replacingOccurrences(of: "/", with: "\\/")))
        await rig.f.attachmentStore.removeStore(rig.location)
        #expect(FileManager.default.fileExists(atPath: forkFile.path))
        #expect(await rig.f.attachmentStore.info(image.id, in: forkLocation) == image)
    }

    @Test func aSourceWithoutAStoreForksWithNone() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let lines = [ConversationRebuildTests.user("hi", at: nil), ConversationRebuildTests.assistant("ok", id: Self.reply, at: nil)]
        try await ConversationRebuildTests.install(ConversationRebuildTests.transcript(lines), for: rig.session, in: rig.f)
        let fork = try await fork(rig)
        let forkLocation = try rig.f.attachmentStore.location(project: fork.projectID, agent: fork.agents[0].id)
        #expect(!FileManager.default.fileExists(atPath: forkLocation.directory.path))
        #expect(try await forkedUser(rig, fork)?.text == "hi")
    }

    @Test func aFailedCopyStillForks() async throws {
        let rig = try await Rig.make()
        defer { rig.f.temp.remove() }
        let (_, file) = try await Self.installSentAttachments(rig)
        // No new agent dir can be made under `attachments/`.
        let attachments = rig.location.directory.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: attachments.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: attachments.path) }
        let fork = try await fork(rig)
        #expect(await rig.f.store.session(fork.id) != nil)
        let forkLocation = try rig.f.attachmentStore.location(project: fork.projectID, agent: fork.agents[0].id)
        #expect(!FileManager.default.fileExists(atPath: forkLocation.directory.path))
        // Not repointed: the file token still names the source's copy, which the fork's store doesn't hold.
        let message = try #require(try await forkedUser(rig, fork))
        #expect(message.attachments?.contains { $0.id == file.id } != true)
    }
}
