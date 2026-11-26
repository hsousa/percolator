import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore
import UniformTypeIdentifiers

@Suite(.timeLimit(.minutes(1))) struct ClaudeAttachmentTests {
    static func content(_ data: Data) throws -> Any? {
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (json["message"] as? [String: Any])?["content"]
    }

    static func events(_ line: String, mode: ClaudeAdapter.Mode) -> [AgentEvent] {
        var adapter = ClaudeAdapter(mode: mode)
        return adapter.decode(Data(line.utf8)).compactMap { if case .event(let event) = $0 { event } else { nil } }
    }

    static func image(_ number: Int, _ prepared: PreparedImage?, path: String = "/s/a.png") -> ResolvedAttachment {
        ResolvedAttachment(number: number, info: AttachmentInfo(id: AttachmentID(hashing: Data(path.utf8)), name: "a.png", kind: .image, mimeType: "image/png", size: 1),
                           path: URL(fileURLWithPath: path), image: prepared)
    }

    static func file(_ number: Int, path: String = "/s/f.log") -> ResolvedAttachment {
        ResolvedAttachment(number: number, info: AttachmentInfo(id: AttachmentID(hashing: Data(path.utf8)), name: "f.log", kind: .file, mimeType: "text/plain", size: 1),
                           path: URL(fileURLWithPath: path))
    }

    static func blocks(_ turn: TurnRequest) throws -> [[String: Any]] {
        try #require(try Self.content(ClaudeAdapter.userMessage(turn)) as? [[String: Any]])
    }

    @Test func noAttachmentsKeepsThePlainStringContent() throws {
        let data = ClaudeAdapter.userMessage(TurnRequest(text: "hi", settings: nil, requestID: "r"))
        #expect(try Self.content(data) as? String == "hi")
        #expect(data.last == UInt8(ascii: "\n"))
    }

    @Test func attachmentsBecomeOrderedTextAndImageBlocks() throws {
        let image = Self.image(1, .inline(mediaType: "image/png", data: Data([1, 2, 3])))
        let turn = TurnRequest(text: "see [Image #1] and [File #2]", settings: nil, requestID: "r", attachments: [image, Self.file(2)])
        let blocks = try Self.blocks(turn)
        try #require(blocks.count == 3)
        #expect(blocks[0]["text"] as? String == "see [Image #1]")
        let source = try #require(blocks[1]["source"] as? [String: Any])
        #expect(blocks[1]["type"] as? String == "image")
        #expect(source["type"] as? String == "base64")
        #expect(source["media_type"] as? String == "image/png")
        #expect(source["data"] as? String == Data([1, 2, 3]).base64EncodedString())
        #expect(blocks[2]["text"] as? String == " and [File #2: /s/f.log]")
    }

    @Test func aTextOnlyAttachmentListStaysOneTextBlock() throws {
        let turn = TurnRequest(text: "log [File #1] done", settings: nil, requestID: "r", attachments: [Self.file(1)])
        let blocks = try Self.blocks(turn)
        #expect(blocks.map { $0["type"] as? String } == ["text"])
        #expect(blocks[0]["text"] as? String == "log [File #1: /s/f.log] done")
    }

    @Test func aRepeatedTokenPlacesTheImageAtEachAndAStrayTokenStaysText() throws {
        let image = Self.image(1, .inline(mediaType: "image/png", data: Data([9])))
        let turn = TurnRequest(text: "[Image #1] again [Image #1] and [Image #7]", settings: nil, requestID: "r", attachments: [image])
        let blocks = try Self.blocks(turn)
        #expect(blocks.map { $0["type"] as? String } == ["text", "image", "text", "image", "text"])
        #expect(blocks.last?["text"] as? String == " and [Image #7]")
    }

    @Test func anAttachmentWithoutItsTokenIsAppended() throws {
        let image = Self.image(1, .inline(mediaType: "image/png", data: Data([9])))
        let turn = TurnRequest(text: "no token here", settings: nil, requestID: "r", attachments: [image])
        let blocks = try Self.blocks(turn)
        #expect(blocks.map { $0["type"] as? String } == ["text", "image"])
        #expect(blocks[0]["text"] as? String == "no token here\n[Image #1]")
    }

    @Test func anUnpreparedImageIsSentAsItsPath() throws {
        for prepared in [PreparedImage.unavailable, nil] {
            let turn = TurnRequest(text: "[Image #1]", settings: nil, requestID: "r", attachments: [Self.image(1, prepared, path: "/nowhere/m.png")])
            let blocks = try Self.blocks(turn)
            #expect(blocks.map { $0["type"] as? String } == ["text"])
            #expect(blocks[0]["text"] as? String == "[Image #1: /nowhere/m.png]")
        }
        // The token is replaced where it was typed; an appended one (no token) is named after the newline.
        let typed = TurnRequest(text: "see [Image #1] and [Image #2] end", settings: nil, requestID: "r", attachments: [
            Self.image(1, .unavailable, path: "/s/a.png"), Self.image(2, .inline(mediaType: "image/png", data: Data([1])), path: "/s/b.png"),
            Self.image(3, .unavailable, path: "/s/c.png"),
        ])
        let blocks = try Self.blocks(typed)
        #expect(blocks.map { $0["type"] as? String } == ["text", "image", "text"])
        #expect(blocks[0]["text"] as? String == "see [Image #1: /s/a.png] and [Image #2]")
        #expect(blocks[2]["text"] as? String == " end\n[Image #3: /s/c.png]")
        // A typed `[File #n]` keeps its word.
        let asFile = TurnRequest(text: "see [File #1]", settings: nil, requestID: "r", attachments: [Self.image(1, .unavailable, path: "/s/a.png")])
        #expect(try Self.blocks(asFile).first?["text"] as? String == "see [File #1: /s/a.png]")
    }

    @Test func claudePreparationInlinesWithinItsLimits() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let heic = temp.url.appending(path: "a.heic")
        try ImageNormalizerTests.write(ImageNormalizerTests.image(width: 8, height: 8, alpha: false, noise: false), as: .heic, to: heic)
        let tiff = temp.url.appending(path: "b.tiff")
        try ImageNormalizerTests.write(ImageNormalizerTests.image(width: 8, height: 8, alpha: false, noise: false), as: .tiff, to: tiff)
        let notImage = temp.url.appending(path: "c.png")
        try Data("not an image".utf8).write(to: notImage)
        let prepared = await ClaudeProvider().prepareAttachments([
            Self.image(1, nil, path: heic.path), Self.image(2, nil, path: temp.url.appending(path: "gone.png").path),
            Self.image(3, nil, path: tiff.path), Self.image(4, nil, path: notImage.path),
        ])
        for index in [0, 2] {
            guard case .inline(let mediaType, _)? = prepared[index].image else { Issue.record("not inlined"); return }
            #expect(mediaType == "image/png")
        }
        #expect(prepared[1].image == .unavailable)
        #expect(prepared[3].image == .unavailable)
    }

    @Test func aTranscriptImageIsNumberedByTheTokenBeforeIt() throws {
        let bytes = Data([1, 2, 3, 4])
        let line = #"{"type":"user","uuid":"u1","timestamp":"2026-11-03T10:00:00Z","message":{"role":"user","content":[{"type":"text","text":"look [Image #2]"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(bytes.base64EncodedString())"}},{"type":"text","text":" here"}]}}"#
        guard case .userMessage(let message)? = Self.events(line, mode: .transcript).first else { Issue.record("no user message"); return }
        #expect(message.text == "look [Image #2] here")
        #expect(message.attachments == [AttachmentResolution.placeholder(AttachmentID(hashing: bytes), number: 2)])
    }

    @Test func anImageWithoutATokenIsUnnumberedAndBadBase64IsSkipped() throws {
        let only = #"{"type":"user","uuid":"u2","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAEC"}}]}}"#
        guard case .userMessage(let message)? = Self.events(only, mode: .transcript).first else { Issue.record("dropped"); return }
        #expect(message.text == "")
        #expect(message.attachments?.map(\.number) == [AttachmentResolution.unnumbered])
        let bad = #"{"type":"user","uuid":"u3","message":{"role":"user","content":[{"type":"text","text":"t"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"!!"}},{"type":"image","source":{"type":"url","url":"https://x"}}]}}"#
        guard case .userMessage(let plain)? = Self.events(bad, mode: .transcript).first else { Issue.record("dropped"); return }
        #expect(plain.attachments == nil)
    }

    @Test func streamModeNeverInventsPlaceholders() throws {
        let line = #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"x"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"AAEC"}}]}}"#
        if case .userMessage(let message)? = Self.events(line, mode: .stream).first { #expect(message.attachments == nil) }
    }

    @Test func aTIFFPromptReachesClaudeAsAPNGImageBlock() async throws {
        let rig = try await AttachmentPromptTests.Rig.make()
        defer { rig.f.temp.remove() }
        let tiff = rig.f.temp.url.appending(path: "p.tiff")
        try ImageNormalizerTests.write(ImageNormalizerTests.image(width: 16, height: 16, alpha: false, noise: false), as: .tiff, to: tiff)
        let data = try Data(contentsOf: tiff)
        let upload = try rig.f.attachmentStore.makeUploadFile(in: rig.location)
        try data.write(to: upload)
        let info = try await rig.f.attachmentStore.commit(upload: upload, in: rig.location, id: AttachmentID(hashing: data), name: "p.tiff",
                                                          mimeType: "image/tiff", kind: .image, size: Int64(data.count))
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        var stream = try await rig.f.agents.subscribe(rig.agent).events.makeAsyncIterator()
        try await rig.prompt("[Image #1]", [PromptAttachment(number: 1, id: info.id)])
        let last = try #require(try await Self.userLine(rig.f.fake))
        let blocks = try #require(try Self.content(Data(last.utf8)) as? [[String: Any]])
        #expect(blocks[1]["type"] as? String == "image")
        #expect((blocks[1]["source"] as? [String: Any])?["media_type"] as? String == "image/png")
        let message = await AttachmentPromptTests.userMessage(&stream)
        #expect(message?.attachments == [PromptAttachment(number: 1, id: info.id, info: info)])
    }

    /// The prompt line Claude was sent, once the fake has logged it.
    static func userLine(_ fake: FakeClaude) async throws -> String? {
        try await fake.waitForStdinLine(containing: #""type":"user""#)
    }

    @Test func manyImagesStayWithinTheTurnsTotal() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let url = temp.url.appending(path: "n.png")
        // 10 × 850 px noise, not 20 × 1000 px: the ImageIO work (5.6 s alone, instrumented) ran out the time limit in a
        // whole coverage run; now ~1 s (#610). Still over the turn's total if nothing were scaled down:
        try ImageNormalizerTests.write(ImageNormalizerTests.image(width: 850, height: 850, alpha: false, noise: true), as: .png, to: url)
        let count = 10
        let fileSize = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect((fileSize + 2) / 3 * 4 * count > 24_000_000)
        let prepared = await ClaudeProvider().prepareAttachments((1...count).map { Self.image($0, nil, path: url.path) })
        #expect(prepared.count == count)
        var total = 0
        for attachment in prepared {
            guard case .inline(_, let data)? = attachment.image else { Issue.record("not inlined"); return }
            total += data.base64EncodedString().utf8.count
        }
        #expect(total <= 24_000_000)
    }

    @Test func zeroImagesPrepareToNothing() async {
        #expect(await ClaudeProvider().prepareAttachments([]).isEmpty)
    }

    // MARK: Rebuilding what was sent (the transcript holds the prepared bytes, not the upload)

    /// Commits `file` as an image for the rig's agent, prompts `[Image #1]`, and returns the image bytes Claude was sent.
    static func promptImage(_ rig: AttachmentPromptTests.Rig, file: URL) async throws -> (info: AttachmentInfo, sent: Data) {
        let data = try Data(contentsOf: file)
        let upload = try rig.f.attachmentStore.makeUploadFile(in: rig.location)
        try data.write(to: upload)
        let info = try await rig.f.attachmentStore.commit(upload: upload, in: rig.location, id: AttachmentID(hashing: data), name: file.lastPathComponent,
                                                          mimeType: "image/x", kind: .image, size: Int64(data.count))
        try rig.f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        try await rig.prompt("see [Image #1]", [PromptAttachment(number: 1, id: info.id)])
        let line = try #require(try await Self.userLine(rig.f.fake))
        let blocks = try #require(try Self.content(Data(line.utf8)) as? [[String: Any]])
        let base64 = try #require((blocks.first { $0["type"] as? String == "image" }?["source"] as? [String: Any])?["data"] as? String)
        return (info, try #require(Data(base64Encoded: base64)))
    }

    static func transcriptLine(_ sent: Data) -> String {
        #"{"type":"user","uuid":"a1","message":{"role":"user","content":[{"type":"text","text":"see [Image #1]"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(sent.base64EncodedString())"}}]}}"#
    }

    static func rebuiltAttachments(_ rig: AttachmentPromptTests.Rig, transcript: String) async throws -> [PromptAttachment]? {
        await rig.f.agents.stop([rig.agent])
        try await ConversationRebuildTests.install(ConversationRebuildTests.transcript([transcript]), for: rig.session, in: rig.f)
        await rig.f.agents.evictIdleConversations()
        let (snapshot, _) = try await rig.f.agents.subscribe(rig.agent)
        let users = snapshot.conversation.items.compactMap { if case .user(let message) = $0 { message } else { nil } }
        return users.last?.attachments
    }

    static func rig(_ f: ManagerFixture) async throws -> AttachmentPromptTests.Rig {
        let session = try await f.rootSession()
        return AttachmentPromptTests.Rig(f: f, session: session, location: try f.attachmentStore.location(project: session.projectID, agent: session.agents[0].id))
    }

    @Test(arguments: ["tiff", "wide"])
    func aConvertedOrDownscaledImageStillRebuildsAsItsStoredAttachment(_ kind: String) async throws {
        let f = try await ManagerFixture.make(recordTurns: true, conversationIdleTimeout: .zero)
        defer { f.temp.remove() }
        let rig = try await Self.rig(f)
        let tiff = kind == "tiff"
        let file = f.temp.url.appending(path: tiff ? "p.tiff" : "w.png")
        try ImageNormalizerTests.write(ImageNormalizerTests.image(width: tiff ? 16 : 9000, height: tiff ? 16 : 20, alpha: false, noise: false),
                                       as: tiff ? .tiff : .png, to: file)
        let (info, sent) = try await Self.promptImage(rig, file: file)
        #expect(AttachmentID(hashing: sent) != info.id) // what Claude got is not the stored file
        #expect(try await Self.rebuiltAttachments(rig, transcript: Self.transcriptLine(sent)) == [PromptAttachment(number: 1, id: info.id, info: info)])
    }

    @Test func theAliasSurvivesAStoreRestartAndAnUnknownHashIsStillOmitted() async throws {
        let f = try await ManagerFixture.make(recordTurns: true, conversationIdleTimeout: .zero)
        defer { f.temp.remove() }
        let rig = try await Self.rig(f)
        let file = f.temp.url.appending(path: "p.tiff")
        try ImageNormalizerTests.write(ImageNormalizerTests.image(width: 16, height: 16, alpha: false, noise: false), as: .tiff, to: file)
        let (info, sent) = try await Self.promptImage(rig, file: file)
        let restarted = AttachmentStore(paths: f.paths, host: ManagerFixture.host)
        #expect(await restarted.aliases(in: rig.location) == [AttachmentID(hashing: sent): info.id])
        #expect(await restarted.index(in: rig.location)[info.id] == info)
        #expect(try await Self.rebuiltAttachments(rig, transcript: Self.transcriptLine(Data([9, 9, 9]))) == nil)
    }

    @Test func aFailedAliasWriteStillRunsTheTurnAndTheRebuildOmitsTheImage() async throws {
        let f = try await ManagerFixture.make(recordTurns: true, conversationIdleTimeout: .zero)
        defer { f.temp.remove() }
        let rig = try await Self.rig(f)
        let file = f.temp.url.appending(path: "p.tiff")
        try ImageNormalizerTests.write(ImageNormalizerTests.image(width: 16, height: 16, alpha: false, noise: false), as: .tiff, to: file)
        let data = try Data(contentsOf: file)
        let upload = try f.attachmentStore.makeUploadFile(in: rig.location)
        try data.write(to: upload)
        let info = try await f.attachmentStore.commit(upload: upload, in: rig.location, id: AttachmentID(hashing: data), name: "p.tiff",
                                                      mimeType: "image/tiff", kind: .image, size: Int64(data.count))
        // The agent's directory refuses new files, so the index write (temp + rename) fails.
        let directory = rig.location.directory.path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory) }
        try f.fake.enqueue(FakeLine.textTurn(reply: "ok"))
        try await rig.prompt("see [Image #1]", [PromptAttachment(number: 1, id: info.id)])
        let line = try #require(try await Self.userLine(f.fake))
        let blocks = try #require(try Self.content(Data(line.utf8)) as? [[String: Any]])
        let base64 = try #require((blocks.first { $0["type"] as? String == "image" }?["source"] as? [String: Any])?["data"] as? String)
        let sent = try #require(Data(base64Encoded: base64))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        #expect(await f.attachmentStore.aliases(in: rig.location).isEmpty)
        #expect(try await Self.rebuiltAttachments(rig, transcript: Self.transcriptLine(sent)) == nil)
    }
}
