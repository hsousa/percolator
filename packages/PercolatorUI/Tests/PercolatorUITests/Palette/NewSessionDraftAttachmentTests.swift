import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing

@testable import PercolatorUI

/// The connection a New Session draft uploads over: every upload finishes at once (unless held); records what the pending
/// forms asked (#908, ADR 0021).
final class PendingTransport: AttachmentTransport {
    struct Recorded {
        var begins: [AttachmentBeginParams] = []
        var cancels: [UInt32] = []
        var moves: [AttachmentMovePendingParams] = []
        var discards: [AttachmentDiscardPendingParams] = []
    }
    let recorded = Mutex(Recorded())
    let holdChunks = Mutex(false)
    let moveError = Mutex<(any Error)?>(nil)
    private let nextID = Mutex<UInt32>(1)

    func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64) async throws -> UInt32 {
        try await beginAttachment(agent: agent, name: name, mimeType: mimeType, size: size, projectID: nil)
    }

    func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64, projectID: ProjectID?) async throws -> UInt32 {
        try Task.checkCancellation()
        recorded.withLock { $0.begins.append(AttachmentBeginParams(agentID: agent, name: name, mimeType: mimeType, size: size, projectID: projectID)) }
        return nextID.withLock { defer { $0 += 1 }; return $0 }
    }

    func sendAttachmentChunk(_ chunk: UploadChunk) async throws {
        try Task.checkCancellation()
        while holdChunks.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(1)) }
    }

    func finishAttachment(_ uploadID: UInt32) async throws -> AttachmentInfo {
        try Task.checkCancellation()
        return AttachmentInfo(id: AttachmentID(hashing: Data([UInt8(uploadID)])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)
    }

    func cancelAttachment(_ uploadID: UInt32) async throws { recorded.withLock { $0.cancels.append(uploadID) } }
    func readAttachment(agent: AgentID, id: AttachmentID) async throws -> AttachmentData { throw CancellationError() }
    func deriveAttachment(agent: AgentID, id: AttachmentID, imageSize: ImageSizePreset) async throws -> AttachmentInfo { throw CancellationError() }

    func movePendingAttachments(agent: AgentID, from: ProjectID, to: ProjectID) async throws {
        recorded.withLock { $0.moves.append(AttachmentMovePendingParams(agentID: agent, fromProjectID: from, toProjectID: to)) }
        if let error = moveError.withLock({ $0 }) { throw error }
    }

    func discardPendingAttachments(agent: AgentID, project: ProjectID) async throws {
        recorded.withLock { $0.discards.append(AttachmentDiscardPendingParams(projectID: project, agentID: agent)) }
    }
}

/// A New Session draft's attachments: the pending core agent id, its move on a project switch, its discard, the create.
@MainActor @Suite(.timeLimit(.minutes(1))) struct NewSessionDraftAttachmentTests {
    let source = FakeNewSessionSource()
    let transport = PendingTransport()
    let app = PaletteFixtures.project("p1", name: "App")
    let site = PaletteFixtures.project("p2", name: "Site", path: "/Users/me/Code/site")
    static let png = UploadSource.data(Data([1]), name: "a.png", mimeType: "image/png")

    func draft() -> NewSessionDraft {
        source.projects = [app, site]
        source.attachmentTransport = transport
        return NewSessionDraft(host: .local, project: app.id, source: source)
    }

    /// Attaches a picture to `draft` and waits until it is stored: the composer's text.
    @discardableResult
    func attach(_ draft: NewSessionDraft, text: String = "see") async -> String {
        let result = draft.composerDraft.attach([ComposerAttachmentFlow.described(Self.png)], text: text, selection: nil)
        await expectEventually("condition") { draft.composerDraft.attachments.items.allSatisfy { $0.state == .ready } }
        return result.text
    }

    // MARK: Mint and upload

    @Test func uploadsGoUnderAClientMintedUUIDOfTheDraftsProject() async throws {
        let draft = draft()
        await attach(draft)
        let begin = try #require(transport.recorded.withLock { $0.begins }.first)
        #expect(begin.agentID == draft.pendingAgent)
        #expect(begin.projectID == app.id)
        // The daemon accepts only the lowercase spelling (`AttachmentService.checkPendingShape`).
        #expect(UUID(uuidString: draft.pendingAgent.local)?.uuidString.lowercased() == draft.pendingAgent.local)
        #expect(draft.pendingAgent.host == app.id.host)
        await attach(draft)
        #expect(Set(transport.recorded.withLock { $0.begins.map(\.agentID) }) == [draft.pendingAgent])  // one id for the draft
    }

    // MARK: Project switch

    @Test func aProjectSwitchMovesTheStagedFilesAndKeepsTheChips() async throws {
        let draft = draft()
        await attach(draft)
        let pending = draft.pendingAgent
        draft.setProject(site.id)
        await draft.settled()
        #expect(transport.recorded.withLock { $0.moves } == [AttachmentMovePendingParams(agentID: pending, fromProjectID: app.id, toProjectID: site.id)])
        #expect(transport.recorded.withLock { $0.begins.count } == 1)  // nothing sent again
        #expect(draft.composerDraft.attachments.items.count == 1 && draft.composerDraft.attachments.items[0].state == .ready)
        #expect(draft.pendingAgent == pending)
        #expect(draft.error == nil)
    }

    @Test func aProjectSwitchWithNothingAttachedSendsNothing() async {
        let draft = draft()
        draft.setProject(site.id)
        await draft.settled()
        #expect(transport.recorded.withLock { $0.moves.isEmpty && $0.discards.isEmpty })
    }

    @Test func aSwitchWithAnUploadInFlightRestartsOnlyThatUploadUnderTheNewProject() async throws {
        let draft = draft()
        await attach(draft)
        transport.holdChunks.withLock { $0 = true }
        _ = draft.composerDraft.attach([ComposerAttachmentFlow.described(Self.png)], text: "and", selection: nil)
        #expect(await waitFor { transport.recorded.withLock { $0.begins.count == 2 } })
        draft.setProject(site.id)
        transport.holdChunks.withLock { $0 = false }
        await draft.settled()
        await expectEventually("both ready") { draft.composerDraft.attachments.items.allSatisfy { $0.state == .ready } }
        #expect(transport.recorded.withLock { $0.begins.map(\.projectID) } == [app.id, app.id, site.id])
        #expect(transport.recorded.withLock { $0.moves.count } == 1)
        #expect(draft.composerDraft.attachments.items.count == 2)
    }

    @Test func aRefusedMoveDropsTheChipsAndSaysSo() async {
        let draft = draft()
        await attach(draft)
        transport.moveError.withLock { $0 = ProtocolError(code: .invalidRequest, message: "exists") }
        draft.setProject(site.id)
        await draft.settled()
        #expect(draft.composerDraft.attachments.items.isEmpty)
        #expect(draft.error != nil)
        // What is left under the old project goes (best effort).
        #expect(transport.recorded.withLock { $0.discards.map(\.projectID) } == [app.id])
    }

    // MARK: Discard

    @Test func droppingTheLastFileDiscardsTheStagedDir() async throws {
        let draft = draft()
        let text = await attach(draft)
        let pending = draft.pendingAgent
        let number = try #require(draft.composerDraft.attachments.items.first?.number)
        _ = draft.composerDraft.remove(number, from: text)
        await draft.settled()
        #expect(transport.recorded.withLock { $0.discards } == [AttachmentDiscardPendingParams(projectID: app.id, agentID: pending)])
    }

    @Test func droppingOneOfTwoFilesDiscardsNothing() async throws {
        let draft = draft()
        var text = await attach(draft)
        text = await attach(draft, text: text)
        let number = try #require(draft.composerDraft.attachments.items.first?.number)
        _ = draft.composerDraft.remove(number, from: text)
        await draft.settled()
        #expect(transport.recorded.withLock { $0.discards.isEmpty })
    }

    @Test func closingTheDraftDiscardsWhatItStaged() async {
        let draft = draft()
        await attach(draft)
        await draft.close()
        #expect(transport.recorded.withLock { $0.discards.map(\.agentID) } == [draft.pendingAgent])
        #expect(draft.composerDraft.attachments.items.isEmpty)
    }

    @Test func closingADraftWithNoFilesSendsNothing() async {
        let draft = draft()
        await draft.close()
        #expect(transport.recorded.withLock { $0.discards.isEmpty })
    }

    // MARK: A scene's drafts (iOS, #909)

    /// The scene's draft on `.local`, holding one staged picture.
    func sceneDraft(in drafts: NewSessionDrafts) async throws -> NewSessionDraft {
        source.projects = [app, site]
        source.attachmentTransport = transport
        let draft = try #require(drafts.draft(on: .local, source: source, requested: app.id, selected: nil))
        await attach(draft)
        return draft
    }

    @Test func aSceneDraftDroppedWithItsProjectDiscardsWhatItStaged() async throws {
        let drafts = NewSessionDrafts()
        let draft = try await sceneDraft(in: drafts)
        drafts.prune([.local: .init(source: source, projects: [site.id])])
        #expect(drafts.drafts.isEmpty)
        await closed(draft)
        #expect(transport.recorded.withLock { $0.discards } == [AttachmentDiscardPendingParams(projectID: app.id, agentID: draft.pendingAgent)])
    }

    /// Waits for a dropped draft's close: its chips go at once, then its discard is answered.
    func closed(_ draft: NewSessionDraft) async {
        await expectEventually("the dropped draft's chips go") { draft.composerDraft.attachments.items.isEmpty }
        await draft.settled()
    }

    @Test func theScenesDraftsGoingDiscardWhatTheyStaged() async throws {
        let drafts = NewSessionDrafts()
        let draft = try await sceneDraft(in: drafts)
        drafts.removeAll()
        #expect(drafts.drafts.isEmpty)
        await closed(draft)
        #expect(transport.recorded.withLock { $0.discards.map(\.agentID) } == [draft.pendingAgent])
    }

    @Test func aSceneDraftReusedOnAnotherProjectMovesItsFiles() async throws {
        let drafts = NewSessionDrafts()
        let draft = try await sceneDraft(in: drafts)
        #expect(drafts.draft(on: .local, source: source, requested: site.id, selected: nil) === draft)
        await draft.settled()
        #expect(transport.recorded.withLock { $0.moves } == [AttachmentMovePendingParams(agentID: draft.pendingAgent, fromProjectID: app.id, toProjectID: site.id)])
        #expect(transport.recorded.withLock { $0.discards.isEmpty })
    }

    @Test func theScenesUITestFileStandsInForThePickerInEveryDraft() throws {
        let file = URL(filePath: "/tmp/attach.png")
        let drafts = NewSessionDrafts(testAttachFile: file)
        source.projects = [app, site]
        let draft = try #require(drafts.draft(on: .local, source: source, requested: app.id, selected: nil))
        #expect(draft.attachmentsInput.testAttachFile == file)
        #expect(NewSessionDrafts().draft(on: .local, source: source, requested: app.id, selected: nil)?.attachmentsInput.testAttachFile == nil)
    }

    // MARK: Create

    /// ↵ in the composer: the draft's press, then its send.
    func send(_ draft: NewSessionDraft, _ text: String) async -> Bool {
        guard case .send(let outgoing) = draft.composerDraft.press(text) else { return false }
        return await draft.composerDraft.send(text, attachments: outgoing)
    }

    @Test func createClaimsThePendingIdAndSendsTheAttachments() async throws {
        let draft = draft()
        let text = await attach(draft, text: "look")
        let pending = draft.pendingAgent
        #expect(await send(draft, text))
        let sent = try #require(source.created.first)
        #expect(sent.agentID == pending)
        #expect(sent.attachments?.map(\.number) == [1])
        #expect(sent.prompt == text)
        // The id belongs to the session now: the next draft stages under a new one, and nothing is discarded.
        #expect(draft.pendingAgent != pending)
        #expect(draft.composerDraft.attachments.items.isEmpty)
        await draft.settled()
        #expect(transport.recorded.withLock { $0.discards.isEmpty })
    }

    @Test func aRefusedCreateKeepsTheChipsAndRetriesWithTheSameId() async throws {
        let draft = draft()
        let text = await attach(draft, text: "look")
        let pending = draft.pendingAgent
        source.refusal = ProtocolError(code: .branchExists, message: "exists")
        #expect(await send(draft, text) == false)
        #expect(draft.composerDraft.attachments.items.count == 1)
        #expect(draft.pendingAgent == pending)
        #expect(await send(draft, text))
        #expect(source.created.map(\.agentID) == [pending, pending])
        #expect(source.created.last?.attachments?.count == 1)
        #expect(transport.recorded.withLock { $0.discards.isEmpty })
    }

    @Test func aCreateWithoutFilesSendsNoAttachments() async throws {
        let draft = draft()
        draft.composerDraft.setText("hello")
        #expect(await send(draft, "hello"))
        #expect(source.created.first?.attachments == nil)
        #expect(source.created.first?.agentID == nil)
    }
}
