import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing

@testable import PercolatorUI

/// An attachment transport whose `finish` waits until the test lets it (`finish(with:)`); `fail()` makes it throw.
final class GatedAttachmentTransport: AttachmentTransport {
    private let gate = AsyncStream<Result<AttachmentInfo, ProtocolError>>.makeStream()

    func finish(with info: AttachmentInfo) { gate.continuation.yield(.success(info)) }
    func fail(_ error: ProtocolError = ProtocolError(code: .internalError, message: "No")) { gate.continuation.yield(.failure(error)) }

    func beginAttachment(agent: AgentID, name: String, mimeType: String, size: Int64) async throws -> UInt32 { 1 }
    func sendAttachmentChunk(_ chunk: UploadChunk) async throws {}
    func finishAttachment(_ uploadID: UInt32) async throws -> AttachmentInfo {
        for await result in gate.stream { return try result.get() }
        throw CancellationError()
    }
    func cancelAttachment(_ uploadID: UInt32) async throws {}
    func readAttachment(agent: AgentID, id: AttachmentID) async throws -> AttachmentData { throw CancellationError() }
    func deriveAttachment(agent: AgentID, id: AttachmentID, imageSize: ImageSizePreset) async throws -> AttachmentInfo {
        throw CancellationError()
    }
}

/// Records what the draft asks of its host (`ComposerDraft.Hooks`); every send is also signalled on `sends`.
@MainActor final class DraftHost {
    var sent: [(String, [PromptAttachment])] = []
    var declined: [String?] = []
    var texts: [String] = []
    var persisted: [ComposerAttachments] = []
    var outcome: ComposerDraft.SendOutcome = .sent
    /// How often the draft ran its after-send step (`Hooks.didSend`), each with the sends started by then.
    var afterSends: [Int] = []
    var deliveries: [PromptDelivery] = []
    private let signal = AsyncStream<String>.makeStream()

    var hooks: ComposerDraft.Hooks {
        ComposerDraft.Hooks(
            send: { [self] text, attachments, terms in
                sent.append((text, attachments))
                declined.append(terms.declining)
                deliveries.append(terms.delivery)
                signal.continuation.yield(text)
                return outcome
            },
            persistText: { [self] in texts.append($0) },
            persistAttachments: { [self] in persisted.append($0) },
            didSend: { [self] in afterSends.append(sent.count) })
    }

    /// The next send's text; nil (and a recorded issue) when none comes within `timeout`.
    func nextSend(timeout: Duration = .seconds(30), sourceLocation: SourceLocation = #_sourceLocation) async -> String? {
        let stream = signal.stream
        let text = await firstOf(timeout: timeout) { for await text in stream { return text }; return nil }
        if text == nil { Issue.record("No send within \(timeout)", sourceLocation: sourceLocation) }
        return text
    }
}

/// `work`'s answer, or nil once `timeout` passes (a guard against a hang, never a wait for a state: the work itself awaits
/// the signal).
@MainActor func firstOf<T: Sendable>(timeout: Duration, _ work: @escaping @MainActor @Sendable () async -> T?) async -> T? {
    await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
        let once = Once(continuation)
        let worker = Task { @MainActor in once.resume(await work()) }
        Task {
            try? await Task.sleep(for: timeout)
            worker.cancel()
            once.resume(nil)
        }
    }
}

/// Resumes a continuation once, whichever side gets there first.
final class Once<T: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<T?, Never>?>

    init(_ continuation: CheckedContinuation<T?, Never>) { self.continuation = Mutex(continuation) }

    func resume(_ value: T?) {
        continuation.withLock { pending in
            pending?.resume(returning: value)
            pending = nil
        }
    }
}

/// Waits for `condition` to hold, driven by observation of the state it reads (no polling); a recorded issue on timeout.
@MainActor func expectEventually(
    _ what: String, timeout: Duration = .seconds(30), sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @escaping @MainActor @Sendable () -> Bool
) async {
    let values = Observations { condition() }
    let met = await firstOf(timeout: timeout) { () -> Bool? in
        for await value in values where value { return true }
        return nil
    }
    if met == nil { Issue.record("Timed out waiting for \(what)", sourceLocation: sourceLocation) }
}

/// Lets every task the main actor already scheduled (a resolved kept press's send) run before asserting nothing happened.
@MainActor func settle() async {
    for _ in 0..<10 { await Task.yield() }
}

/// The kept press and the draft's attachments live outside the composer (#130): these run with no view at all.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerDraftTests {
    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
    static let info = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)
    static let png = UploadSource.data(Data([1]), name: "a.png", mimeType: "image/png")

    static func make(_ host: DraftHost, transport: GatedAttachmentTransport, text: String = "") -> ComposerDraft {
        let uploads = AttachmentUploads(agent: agent, transport: { transport })
        return ComposerDraft(text: text, attachments: ComposerAttachments(), uploads: uploads, hooks: host.hooks)
    }

    /// Attaches `png` to an empty draft: "see [Image #1]".
    static func attached(_ draft: ComposerDraft) -> String {
        let result = draft.attach([ComposerAttachmentFlow.described(png)], text: "see", selection: nil)
        return result.text
    }

    @Test func aKeptPressSendsWhenTheUploadFinishesWithNoComposer() async {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        let draft = Self.make(host, transport: transport)
        let text = Self.attached(draft)
        #expect(text == "see [Image #1]")
        #expect(draft.press(text) == .wait)
        #expect(draft.pendingSend == text && draft.isBusy)
        // The composer goes away here: nothing but the draft is left.
        transport.finish(with: Self.info)
        #expect(await host.nextSend() == text)
        await expectEventually("the send's answer") { !draft.isBusy }
        #expect(host.sent.map(\.0) == [text])
        #expect(host.sent.first?.1 == [PromptAttachment(number: 1, id: Self.info.id, info: Self.info)])
        #expect(draft.pendingSend == nil)
        #expect(draft.text == "")
        #expect(host.texts.last == "")
        #expect(draft.attachments.isEmpty)
        #expect(host.persisted.last?.isEmpty == true)
        #expect(draft.uploads.states.isEmpty)
    }

    /// #930: a kept press declines the request pending when it was pressed, whatever appeared while the upload ran.
    @Test func aKeptPressDeclinesWhatWasPendingAtThePress() async {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        let draft = Self.make(host, transport: transport)
        let text = Self.attached(draft)
        #expect(draft.press(text, .init(declining: "r1", delivery: .afterTurn)) == .wait)
        transport.finish(with: Self.info)
        #expect(await host.nextSend() == text)
        await expectEventually("the send's answer") { !draft.isBusy }
        #expect(host.declined == ["r1"])
        #expect(await draft.send("plain", attachments: []))
        #expect(host.declined == ["r1", nil])
        // #1512: and goes when it was meant to then.
        #expect(host.deliveries == [.afterTurn, .now])
    }

    /// #800: a kept press resolving while no composer shows the agent still runs the after-send step (re-pin, start error
    /// cleared), once, before the send goes out.
    @Test func aKeptPressRunsTheAfterSendStepOnceWithNoComposer() async {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        let draft = Self.make(host, transport: transport)
        let text = Self.attached(draft)
        #expect(draft.press(text) == .wait)
        #expect(host.afterSends.isEmpty, "a kept press isn't sent yet")
        transport.finish(with: Self.info)
        #expect(await host.nextSend() == text)
        await expectEventually("the send's answer") { !draft.isBusy }
        await settle()
        #expect(host.afterSends == [0])
    }

    /// Every send started runs it, a refused one too (the person pressed Send; the error banner then is the refusal's).
    @Test func aRefusedSendRunsTheAfterSendStepToo() async {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        host.outcome = .refused(nil)
        let draft = Self.make(host, transport: transport)
        #expect(await draft.send("go", attachments: []) == false)
        #expect(await draft.send("again", attachments: []) == false)
        #expect(host.afterSends == [0, 1])
    }

    @Test func anEditCancelsTheKeptPress() async {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        let draft = Self.make(host, transport: transport)
        let text = Self.attached(draft)
        #expect(draft.press(text) == .wait)
        draft.setText(text + " more")
        #expect(draft.pendingSend == nil)
        transport.finish(with: Self.info)
        await expectEventually("the upload ready") { draft.attachments.items.first?.state == .ready }
        // A kept press would have resolved on this very change (busy at once, its send scheduled).
        #expect(!draft.isBusy)
        await settle()
        #expect(host.sent.isEmpty)
    }

    @Test func attachingOrRemovingCancelsTheKeptPress() {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        let draft = Self.make(host, transport: transport)
        let text = Self.attached(draft)
        #expect(draft.press(text) == .wait)
        _ = draft.remove(1, from: text)
        #expect(draft.pendingSend == nil)
    }

    @Test func aFailedUploadCancelsTheKeptPress() async {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        let draft = Self.make(host, transport: transport)
        let text = Self.attached(draft)
        #expect(draft.press(text) == .wait)
        transport.fail()
        await expectEventually("the upload failed") { draft.attachments.items.first?.isError == true }
        #expect(draft.pendingSend == nil)
        #expect(!draft.isBusy)
        await settle()
        #expect(host.sent.isEmpty)
    }

    @Test func aRefusalWhileAwayMarksTheItemMissingInThePersistedDraft() async {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        host.outcome = .refused(ProtocolError(code: .attachmentNotFound, message: "No attachment \(Self.info.id.rawValue)"))
        let draft = Self.make(host, transport: transport)
        let text = Self.attached(draft)
        #expect(draft.press(text) == .wait)
        transport.finish(with: Self.info)
        #expect(await host.nextSend() == text)
        await expectEventually("the refusal handled") { !draft.isBusy }
        #expect(draft.attachments.items.first?.state == .missing)
        #expect(host.persisted.last?.items.first?.state == .missing)
        #expect(draft.text == text) // nothing sent: the text stays
    }

    /// The design: dimmed (detached) attachments are dropped on send too; one attached while the send was in flight stays.
    @Test func aSuccessfulSendClearsEveryAttachmentItHad() async {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        var draft = ComposerAttachments()
        let placed = UploadToken(), detached = UploadToken()
        _ = draft.add(name: "a", kind: .image, size: 1, token: placed)
        _ = draft.add(name: "b", kind: .image, size: 1, token: detached)
        draft.apply([placed: .ready(Self.info), detached: .ready(Self.info)])
        let model = ComposerDraft(
            text: "x [Image #1]", attachments: draft, uploads: AttachmentUploads(agent: Self.agent, transport: { transport }), hooks: host.hooks)
        guard case .send(let outgoing) = model.press("x [Image #1]") else { Issue.record("not ready"); return }
        #expect(await model.send("x [Image #1]", attachments: outgoing))
        #expect(model.attachments.isEmpty)
        #expect(model.attachments.nextNumber == 3) // numbers still never reused
    }

    @Test func aSlashCommandLeavesTheAttachments() async {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        let model = Self.make(host, transport: transport)
        _ = Self.attached(model)
        #expect(model.press("/review") == .send([]))
        #expect(await model.send("/review", attachments: []))
        #expect(model.attachments.items.count == 1)
    }

    /// A send under way is the transcript's to show: the composer is already empty, with no spinner. A refusal brings
    /// the prompt and its attachment back, ahead of what was typed meanwhile; the host's stored draft was never emptied.
    @Test(arguments: [false, true]) func theComposerEmptiesAsASendStarts(refused: Bool) async {
        let transport = GatedAttachmentTransport()
        let answer = AsyncStream<ComposerDraft.SendOutcome>.makeStream()
        let host = DraftHost()
        var hooks = host.hooks
        hooks.send = { _, _, _ in
            for await outcome in answer.stream { return outcome }
            return .refused(nil)
        }
        var attachments = ComposerAttachments()
        let token = UploadToken()
        _ = attachments.add(name: "a", kind: .image, size: 1, token: token)
        attachments.apply([token: .ready(Self.info)])
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        let draft = ComposerDraft(text: "x [Image #1]", attachments: attachments, uploads: uploads, hooks: hooks)
        let sending = Task { await draft.send("x [Image #1]", attachments: attachments.outgoing("x [Image #1]")) }
        await expectEventually("the send under way") { draft.isBusy }
        #expect(draft.text == "" && draft.attachments.isEmpty)
        #expect(!draft.showsProgress)
        #expect(host.texts.isEmpty && host.persisted.isEmpty)
        draft.setText("next")
        answer.continuation.yield(refused ? .refused(nil) : .sent)
        #expect(await sending.value == !refused)
        #expect(draft.text == (refused ? "x [Image #1]\n\nnext" : "next"))
        #expect(draft.attachments.items.map(\.number) == (refused ? [1] : []))
        if !refused { #expect(host.persisted.last?.isEmpty == true) }
    }

    /// The host (and the window's `windows.json`) hears of what it keeps (ready items, numbers), not every progress tick.
    @Test func progressIsNotPersistedReadinessIs() {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        let model = Self.make(host, transport: transport)
        let token = UploadToken()
        _ = Self.attached(model)
        let afterAttach = host.persisted.count
        #expect(afterAttach == 1) // the new number
        model.apply([model.attachments.items[0].token ?? token: .uploading(0.5)])
        model.apply([model.attachments.items[0].token ?? token: .uploading(0.7)])
        #expect(host.persisted.count == afterAttach)
        model.apply([model.attachments.items[0].token ?? token: .ready(Self.info)])
        #expect(host.persisted.count == afterAttach + 1)
        #expect(ComposerDraft.Persisted(host.persisted.last ?? ComposerAttachments()) == ComposerDraft.Persisted(model.attachments))
    }

    /// A dropped draft (agent gone, host switched) leaves no task following the uploads behind.
    @Test func aDroppedDraftStopsFollowingTheUploads() async throws {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        let uploads = AttachmentUploads(agent: Self.agent, transport: { transport })
        var draft: ComposerDraft? = ComposerDraft(text: "", attachments: ComposerAttachments(), uploads: uploads, hooks: host.hooks)
        let watch = try #require(draft?.watch)
        draft = nil
        let ended = await firstOf(timeout: .seconds(30)) { () -> Bool? in
            await watch.value
            return true
        }
        #expect(ended == true)
        #expect(watch.isCancelled)
        _ = uploads // the uploads live on: only the draft went
    }

    @Test func editRestoreCancelsAKeptPressAndSaysWhatDidntFit() {
        let host = DraftHost(), transport = GatedAttachmentTransport()
        let model = Self.make(host, transport: transport)
        let text = Self.attached(model)
        #expect(model.press(text) == .wait)
        let restored = model.restore(ComposerInsertion(text: "q", attachments: []), text: text)
        #expect(model.pendingSend == nil)
        #expect(restored.text == text + "\n\nq")
    }
}
