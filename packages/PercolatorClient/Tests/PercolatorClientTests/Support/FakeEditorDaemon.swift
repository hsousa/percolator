import Foundation
import PercolatorProtocol
@testable import PercolatorClient

/// One editor buffer the way `EditorBuffers` keeps it (#1169): edits against an older revision carried through the later
/// ones with `TextOT`, each applied revision pushed to every holder. Each connection (`link(_:)`) holds it at most once
/// (a reopen replaces); a held connection's pushes may be `pause`d and `release`d to stage concurrency.
actor FakeEditorDaemon {
    private struct Entry {
        let revision: Int
        let ops: [TextOp]
        let author: TextAuthor
    }

    private struct Holder {
        let author: TextAuthor
        let continuation: AsyncStream<EditorEvent>.Continuation
        var paused = false
        var waiting: [EditorEvent] = []
    }

    let session: SessionID
    let bufferID = "b1"
    private(set) var epoch = "e1"
    private(set) var text: String
    private(set) var revision = 0
    private var history: [Entry] = []
    /// The text at each revision of this epoch.
    private var texts: [Int: String]
    private var holders: [Int: Holder] = [:]
    private var nextHolder = 1
    private var closedLinks: Set<Int> = []
    var editable = true
    var reason: EditorReadOnlyReason?
    /// `editor.open` refusals, taken first to last.
    private var openRefusals: [any Error] = []
    /// `editor.edit` refusals, taken first to last (the edit isn't applied).
    private var editRefusals: [ProtocolError] = []
    private(set) var opens: [(link: Int, unlock: Bool)] = []
    private(set) var closes = 0
    private(set) var edits: [EditorEditParams] = []
    /// `editor.select` reports (#1174), in order.
    private(set) var selects: [EditorSelectParams] = []
    /// nil: answers no buffer (a read-only preview).
    var holds = true
    /// Save outcomes (#1204): nil = an older daemon that reports none.
    private(set) var savedRevision: Int?
    private(set) var saveFailure: String?

    init(session: SessionID, text: String) {
        self.session = session
        self.text = text
        texts = [0: text]
    }

    nonisolated func link(_ id: Int) -> FakeEditorLink { FakeEditorLink(daemon: self, id: id) }

    func refuseNextOpen(_ error: any Error) { openRefusals.append(error) }
    /// `editor.select` refusals, taken first to last.
    private var selectRefusals: [ProtocolError] = []
    func refuseNextSelect(_ error: ProtocolError) { selectRefusals.append(error) }
    func select(_ params: EditorSelectParams) throws {
        selects.append(params)
        if !selectRefusals.isEmpty { throw selectRefusals.removeFirst() }
    }
    func refuseNextEdit(_ error: ProtocolError) { editRefusals.append(error) }
    func setHolds(_ holds: Bool) { self.holds = holds }

    /// Holds `link`'s pushes until `release`.
    func pause(_ link: Int) { holders[link]?.paused = true }

    func release(_ link: Int) {
        guard var holder = holders[link] else { return }
        holder.paused = false
        for event in holder.waiting { holder.continuation.yield(event) }
        holder.waiting = []
        holders[link] = holder
    }

    var holderCount: Int { holders.count }

    /// Yields `event` to `link`'s hold as is (a stale, duplicate or out-of-order push).
    func inject(_ event: EditorEvent, to link: Int) { holders[link]?.continuation.yield(event) }

    /// The next `editor.edit` is lost with its connection: never applied, the link closed.
    func loseNextEdit() { losesNextEdit = true }
    private var losesNextEdit = false

    /// The next `editor.edit` is applied, then its connection drops before the answer (and every push) goes out.
    func dropAfterNextEdit() { dropsAfterNextEdit = true }
    private var dropsAfterNextEdit = false

    /// Another writer's edit (a second client, or `TextAuthor.disk`), applied like any.
    func foreignEdit(_ ops: [TextOp], base: Int? = nil, by author: TextAuthor) throws {
        _ = try apply(ops, base: base ?? revision, author: author)
    }

    /// Reports save outcomes from now on (a buffer on disk at `revision`), like a 169+ daemon.
    func reportSaves(revision: Int = 0) { savedRevision = revision }

    /// A save outcome pushed to every holder.
    func saved(revision: Int, failure: String? = nil) {
        savedRevision = revision
        saveFailure = failure
        push(.saved(EditorSaved(sessionID: session, bufferID: bufferID, epoch: epoch, revision: revision, failure: failure)))
    }

    /// Editability change pushed to every holder.
    func setEditable(_ editable: Bool, reason: EditorReadOnlyReason?) {
        self.editable = editable
        self.reason = editable ? nil : reason
        let state = EditorState(sessionID: session, bufferID: bufferID, epoch: epoch, editable: editable, reason: self.reason)
        push(.state(state))
    }

    /// The daemon restarted: `text` is what the file holds, a new epoch, every hold and every link that opened gone.
    func restart(text: String) {
        for holder in holders.values { holder.continuation.finish() }
        holders = [:]
        closedLinks.formUnion(opens.map(\.link))
        self.text = text
        revision = 0
        history = []
        texts = [0: text]
        epoch = "e\(Int(epoch.dropFirst())! + 1)"
    }

    /// `link`'s connection dropped: its stream ends, every later call fails.
    func disconnect(_ link: Int) {
        holders.removeValue(forKey: link)?.continuation.finish()
        closedLinks.insert(link)
    }

    /// Ends `link`'s hold with a `closed` state (fell behind) while its connection stays.
    func close(_ link: Int) {
        guard let holder = holders.removeValue(forKey: link) else { return }
        holder.continuation.yield(.state(EditorState(
            sessionID: session, bufferID: bufferID, epoch: epoch, editable: editable, reason: reason, closed: true
        )))
        holder.continuation.finish()
    }

    // MARK: Requests

    /// The next `editor.edit` applies (and pushes) at once, but its answer waits until `releaseEditAnswer`.
    func holdNextEditAnswer() { holdsNextEditAnswer = true }
    private var holdsNextEditAnswer = false
    private var heldEditAnswer: CheckedContinuation<Void, Never>?

    func releaseEditAnswer() {
        heldEditAnswer?.resume()
        heldEditAnswer = nil
    }

    var isHoldingAnEditAnswer: Bool { heldEditAnswer != nil }

    /// The next `editor.open` waits (counted in `opens`) until `releaseOpen`.
    func holdNextOpen() { holdsNextOpen = true }
    private var holdsNextOpen = false
    private var heldOpen: CheckedContinuation<Void, Never>?

    func releaseOpen() {
        heldOpen?.resume()
        heldOpen = nil
    }

    func open(link: Int, unlock: Bool) async throws -> EditorOpening {
        guard !closedLinks.contains(link) else { throw ClientError.connectionClosed }
        opens.append((link, unlock))
        if holdsNextOpen {
            holdsNextOpen = false
            await withCheckedContinuation { heldOpen = $0 }
        }
        if !openRefusals.isEmpty { throw openRefusals.removeFirst() }
        if unlock, reason == .outsideWorkspace {
            editable = true
            reason = nil
        }
        guard holds else { return EditorOpening(opened: EditorOpened(editable: false, reason: .binary, buffer: nil), events: nil) }
        holders.removeValue(forKey: link)?.continuation.finish()
        let author = TextAuthor("c\(nextHolder)")
        nextHolder += 1
        let (stream, continuation) = AsyncStream.makeStream(of: EditorEvent.self)
        holders[link] = Holder(author: author, continuation: continuation)
        let buffer = EditorBuffer(
            bufferID: bufferID, epoch: epoch, revision: revision, text: text, author: author, lineEnding: .lf, savedRevision: savedRevision,
            saveFailure: saveFailure
        )
        return EditorOpening(opened: EditorOpened(editable: editable, reason: reason, buffer: buffer), events: stream)
    }

    func edit(link: Int, _ params: EditorEditParams) async throws -> Int {
        guard !closedLinks.contains(link) else { throw ClientError.connectionClosed }
        edits.append(params)
        if losesNextEdit {
            losesNextEdit = false
            disconnect(link)
            throw ClientError.connectionClosed
        }
        guard let holder = holders[link], params.epoch == epoch, params.bufferID == bufferID else {
            throw ProtocolError(code: .notFound, message: "This file was reloaded; open it again")
        }
        if !editRefusals.isEmpty { throw editRefusals.removeFirst() }
        guard editable else { throw ProtocolError(code: .invalidRequest, message: "read-only") }
        do {
            if dropsAfterNextEdit {
                dropsAfterNextEdit = false
                pause(link)
                _ = try apply(params.ops, base: params.baseRevision, author: holder.author, validating: true)
                disconnect(link)
                throw ClientError.connectionClosed
            }
            let revision = try apply(params.ops, base: params.baseRevision, author: holder.author, validating: true)
            if holdsNextEditAnswer {
                holdsNextEditAnswer = false
                await withCheckedContinuation { heldEditAnswer = $0 }
            }
            return revision
        } catch let error as ProtocolError {
            throw error
        } catch let error as ClientError {
            throw error
        } catch {
            throw ProtocolError(code: .invalidRequest, message: "\(error)")
        }
    }

    func close(link: Int, bufferID: String) throws {
        guard !closedLinks.contains(link) else { throw ClientError.connectionClosed }
        closes += 1
        holders.removeValue(forKey: link)?.continuation.finish()
    }

    /// `editor.saveCopy` (#1175): recorded; refused when the link holds nothing, or with the next queued refusal.
    private(set) var copies: [EditorSaveCopyParams] = []
    private var copyRefusals: [ProtocolError] = []
    func refuseNextCopy(_ error: ProtocolError) { copyRefusals.append(error) }

    func saveCopy(link: Int, _ params: EditorSaveCopyParams) throws {
        guard holders[link] != nil, params.bufferID == bufferID else { throw ProtocolError(code: .notFound, message: "not held") }
        if !copyRefusals.isEmpty { throw copyRefusals.removeFirst() }
        copies.append(params)
    }

    // MARK: OT

    private func apply(_ ops: [TextOp], base: Int, author: TextAuthor, validating: Bool = false) throws -> Int {
        guard base <= revision else { throw ProtocolError(code: .invalidRequest, message: "ahead") }
        let later = history.filter { $0.revision > base }
        if validating, let baseText = texts[base] { try TextOT.validate(ops, in: baseText) }
        var carried = ops
        for entry in later { carried = try TextOT.transform(carried, by: author, entry.ops, by: entry.author).0 }
        guard !carried.isEmpty else { return revision }
        text = try TextOT.apply(carried, to: text)
        revision += 1
        history.append(Entry(revision: revision, ops: carried, author: author))
        texts[revision] = text
        push(.ops(EditorOps(sessionID: session, bufferID: bufferID, epoch: epoch, revision: revision, ops: carried, author: author)))
        return revision
    }

    private func push(_ event: EditorEvent) {
        for (link, var holder) in holders {
            if holder.paused {
                holder.waiting.append(event)
                holders[link] = holder
            } else {
                holder.continuation.yield(event)
            }
        }
    }
}

/// One connection to a `FakeEditorDaemon`.
struct FakeEditorLink: EditorSource {
    let daemon: FakeEditorDaemon
    let id: Int

    func openEditor(session: SessionID, path: String, unlock: Bool) async throws -> EditorOpening {
        try await daemon.open(link: id, unlock: unlock)
    }

    func editEditor(_ params: EditorEditParams) async throws -> Int {
        try await daemon.edit(link: id, params)
    }

    func closeEditor(session: SessionID, bufferID: String) async throws {
        try await daemon.close(link: id, bufferID: bufferID)
    }

    func saveEditorCopy(_ params: EditorSaveCopyParams) async throws {
        try await daemon.saveCopy(link: id, params)
    }

    func selectEditor(_ params: EditorSelectParams) async throws {
        try await daemon.select(params)
    }
}
