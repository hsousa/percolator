import Foundation
import Observation
import PercolatorProtocol

/// A caret or selection in UTF-16 units of `EditorSession.text`.
public struct EditorSelection: Hashable, Sendable {
    public var location: Int
    public var length: Int

    public init(location: Int, length: Int = 0) {
        self.location = location
        self.length = length
    }

    /// Where this selection lands once `ops` (in order) changed the text around it: text inserted at an edge stays
    /// outside, a replaced range holding an edge moves it after the replacement.
    public func mapped(through ops: [TextOp]) -> EditorSelection {
        let start = TextOT.map(location, through: ops)
        let end = TextOT.map(location + length, through: ops)
        return EditorSelection(location: start, length: max(0, end - start))
    }
}

/// A change to `EditorSession.text` a host view applies to its own copy: `ops` in order, against the text before.
public struct EditorTextChange: Sendable, Equatable {
    public enum Origin: Sendable, Equatable {
        /// The buffer's first text (one op replacing everything).
        case loaded
        /// Another holder's or the disk's edit (`TextAuthor.disk`).
        case remote(TextAuthor)
        case undo
        case redo
        /// A local edit made through another observer (two windows on one file).
        case local
        /// A reopen merged the fresh buffer with unsent local edits, or local edits the daemon refused were dropped.
        case rebased
    }

    public let ops: [TextOp]
    public let origin: Origin
}

/// The daemon's word on a buffer's autosave (#1204, `EditorSession.saveReport`).
public struct EditorSaveReport: Equatable, Sendable {
    /// Every edit this model made or received is on disk.
    public var saved: Bool
    /// Why the daemon's last write failed (daemon-worded, lower case); nil once a write lands.
    public var failure: String?

    public init(saved: Bool, failure: String? = nil) {
        self.saved = saved
        self.failure = failure
    }
}

/// An observer of `EditorSession` changes (`observe`).
public struct EditorObserverID: Hashable, Sendable {
    let raw: UInt64
}

/// One file's editor buffer as a model every host drives (#1169, ADR 0038), shared per (session, path) by
/// `EditorSessionRegistry`. A classic one-server OT client: local edits apply at once, one edit is in flight to the daemon
/// and the rest queue behind it; pushed ops of other holders (and the disk) are transformed against both before they
/// apply. Its own edit's push acknowledges it. Undo/redo cover this model's edits only, transformed through every later
/// op. A reconnect or a reloaded buffer (new epoch) merges the fresh text with unsent local edits and resends the
/// difference.
@MainActor @Observable
public final class EditorSession {
    public enum Phase: Equatable, Sendable {
        /// Opening, nothing shown yet.
        case loading
        /// The buffer is held; `isEditable`/`readOnlyReason` say whether edits go.
        case open
        /// Connection lost or the buffer ended; `text` stays and keeps local edits until the reopen merges them.
        case reconnecting
        /// The daemon can't hold this file (too large, binary, not UTF-8): the host shows a read-only preview.
        case previewOnly(EditorReadOnlyReason?)
        /// The daemon predates editing: the host shows a read-only preview.
        case unsupported
        /// The open was refused (file missing, outside the read scope, too many open): no retrying.
        case failed(ProtocolError)
    }

    /// Undo steps kept; older ones are dropped.
    static let maxUndoDepth = 500
    /// Queued local ops past which they collapse into one diff (keeps transforms ordered and cheap).
    static let maxQueuedOps = 256
    /// Reopens in a row whose stream ended with no push before the backoff applies.
    static let maxQuietReopens = 3
    /// What `stop` waits, at most, for unsent edits to land and for the close.
    static let farewellLimit: Duration = .seconds(1)

    public let key: FilePreviewKey
    public private(set) var phase: Phase = .loading
    /// The local text: the daemon's plus this model's unacknowledged edits.
    public private(set) var text = ""
    /// The daemon accepts edits (no `readOnlyReason`).
    public private(set) var isEditable = false
    public private(set) var readOnlyReason: EditorReadOnlyReason?
    /// The line ending a host inserts for a new line.
    public private(set) var lineEnding: EditorLineEnding = .lf
    public private(set) var hasBOM = false
    public private(set) var canUndo = false
    public private(set) var canRedo = false
    /// Local edits the daemon hasn't acknowledged yet (sent or queued).
    public private(set) var hasPendingEdits = false
    /// Set when local edits the daemon refused twice were dropped (the text went back to the daemon's).
    public private(set) var droppedEdits: ProtocolError?
    /// What the daemon says of its autosave (#1204); nil when it doesn't say (an older daemon): hosts derive it.
    public private(set) var saveReport: EditorSaveReport?

    /// Edits are taken now: the buffer is (or was, while reconnecting) editable.
    public var canEdit: Bool { (phase == .open || phase == .reconnecting) && isEditable }
    /// A file outside the workspace the person may unlock ("Edit anyway").
    public var canUnlock: Bool { phase == .open && readOnlyReason == .outsideWorkspace }
    /// "Save a Copy…" (#1175): the buffer is held, read-only because the file can't be written or is outside the workspace.
    public var canSaveCopy: Bool {
        phase == .open && !stopping && (readOnlyReason == .noWritePermission || readOnlyReason == .outsideWorkspace)
    }

    @ObservationIgnored private let provider: @MainActor () -> (any EditorSource)?
    @ObservationIgnored private let backoff: Backoff
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let hold: TopicHold
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var stopped = false
    /// `stop` began (it may still be waiting for pending edits).
    @ObservationIgnored private var stopping = false

    // MARK: Buffer state

    private struct Held {
        let source: any EditorSource
        let bufferID: String
        let epoch: String
        let author: TextAuthor
    }

    /// What became of the edit in flight, as far as this model knows.
    private enum Fate { case pending, applied, refused }

    @ObservationIgnored private var held: Held?
    /// Bumped by each open: pushes and answers of an older hold change nothing.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var confirmedRevision = 0
    /// The newest revision the daemon says is on disk (`EditorSaved`); nil: it doesn't report saves.
    @ObservationIgnored private var diskRevision: Int?
    @ObservationIgnored private var saveFailure: String?
    /// The daemon's text at `confirmedRevision`.
    @ObservationIgnored private var confirmedText = ""
    @ObservationIgnored private var inFlight: [TextOp]?
    @ObservationIgnored private var inFlightFate = Fate.pending
    @ObservationIgnored private var editTask: Task<Void, Never>?
    /// +1 per edit sent: an answer only speaks for its own edit (an acknowledged one's late answer changes nothing).
    @ObservationIgnored private var editSequence = 0
    /// Local ops after `inFlight`, in order.
    @ObservationIgnored private var queued: [TextOp] = []
    /// The first edit after a reopen carries unsent local edits: refused again, they are dropped.
    @ObservationIgnored private var resending = false
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var reopenRequested = false
    @ObservationIgnored private var wantsUnlock = false
    /// The current stream delivered something (a reopen that ends quietly counts toward `maxQuietReopens`).
    @ObservationIgnored private var delivered = false

    // MARK: Undo

    /// Each entry undoes (or redoes) one step: ops against the current local text.
    @ObservationIgnored private var undoStack: [[TextOp]] = []
    @ObservationIgnored private var redoStack: [[TextOp]] = []
    @ObservationIgnored private var coalescible = false

    // MARK: Observers

    @ObservationIgnored private var observers: [EditorObserverID: @MainActor (EditorTextChange) -> Void] = [:]
    @ObservationIgnored private var nextObserver: UInt64 = 1
    @ObservationIgnored private var drainSignal: AsyncStream<Void>.Continuation?
    /// The caret/selection a host last reported (#1174), in `text`'s units (carried through every change since).
    @ObservationIgnored private var reportedSelection: EditorSelection?
    /// `reportedSelection` hasn't reached the daemon's current hold yet.
    @ObservationIgnored private var selectionUnsent = false
    @ObservationIgnored private var selectTask: Task<Void, Never>?

    public init(
        key: FilePreviewKey,
        source: @escaping @MainActor () -> (any EditorSource)?,
        backoff: Backoff = .standard,
        clock: any Clock<Duration> = ContinuousClock(),
        topic: SessionTopic? = nil
    ) {
        self.key = key
        provider = source
        self.backoff = backoff
        self.clock = clock
        hold = TopicHold(topic)
    }

    /// Calls `handler` with every change to `text` (except a local edit `from` this observer) until `removeObserver`.
    public func observe(_ handler: @escaping @MainActor (EditorTextChange) -> Void) -> EditorObserverID {
        let id = EditorObserverID(raw: nextObserver)
        nextObserver += 1
        observers[id] = handler
        return id
    }

    public func removeObserver(_ id: EditorObserverID) { observers[id] = nil }

    // MARK: Lifecycle

    public func start(after previous: Task<Void, Never>? = nil) {
        guard task == nil, !stopped else { return }
        task = Task {
            await previous?.value
            await run()
        }
    }

    /// Lets unsent edits land (bounded), closes the buffer (bounded: its answer waits for the daemon's flush), then leaves
    /// the topic. Nothing changes after it.
    public func stop() async {
        guard !stopping else { return }
        stopping = true
        if hasPendingEdits, phase == .open, isEditable { await bounded { await self.drained() } }
        stopped = true
        let running = task
        running?.cancel()
        pump?.cancel()
        await running?.value
        task = nil
        pump = nil
        drainSignal?.finish()
        drainSignal = nil
        observers.removeAll()
        if let held {
            self.held = nil
            // Unstructured: a hung close never holds the stop past `farewellLimit`.
            let session = key.session
            let closing = Task { try? await held.source.closeEditor(session: session, bufferID: held.bufferID) }
            await bounded { await closing.value }
        }
        guard running != nil else { return }
        await hold.leave()
    }

    /// "Edit anyway" for a file outside the workspace: reopens with `unlock`.
    public func unlock() {
        guard canUnlock else { return }
        wantsUnlock = true
        requestReopen()
    }

    /// Writes the held buffer's text to `path` (workspace-relative) as a new file (`editor.saveCopy`); `fileExists` unless
    /// `replace`. Any editability (the file may have turned writable since the sheet opened); not held: `notFound`.
    public func saveCopy(to path: String, replace: Bool) async throws {
        guard !stopping, let held else { throw ProtocolError(code: .notFound, message: "This file isn't open") }
        try await held.source.saveEditorCopy(EditorSaveCopyParams(sessionID: key.session, bufferID: held.bufferID, path: path, replace: replace))
    }

    // MARK: Editing

    /// Applies a local edit (ops in order against `text`), queues it for the daemon and records its undo. `coalescing`
    /// joins it to the previous undo step (typing) unless something broke the run (`breakUndoCoalescing`, undo, redo).
    /// `observer` already shows it (it isn't told). False when edits aren't taken or the ops don't fit `text` (out of
    /// bounds, a split surrogate pair, past `EditorLimits.maxBytes`): the host reverts its copy.
    @discardableResult
    public func edit(_ ops: [TextOp], coalescing: Bool = false, from observer: EditorObserverID? = nil) -> Bool {
        guard canEdit else { return false }
        guard !ops.isEmpty else { return true }
        let before = text
        guard let after = try? TextOT.apply(ops, to: before), after.utf8.count <= EditorLimits.maxBytes,
              let inverse = try? TextOT.invert(ops, appliedTo: before) else { return false }
        let joins = coalescing && coalescible && !undoStack.isEmpty
        // A joined step's undo runs this edit's inverse first, then the step's own (still against the text before).
        let last = joins ? undoStack.removeLast() : nil
        applyOwn(ops, giving: after, origin: .local, skipping: observer)
        if let last { undoStack.append(inverse + last) } else { pushUndo(inverse) }
        redoStack = []
        coalescible = true
        refreshUndo()
        flush()
        return true
    }

    /// `edit` of one range.
    @discardableResult
    public func replace(_ range: EditorSelection, with replacement: String, coalescing: Bool = false, from observer: EditorObserverID? = nil) -> Bool {
        edit([TextOp(offset: range.location, length: range.length, text: replacement)], coalescing: coalescing, from: observer)
    }

    /// The next edit starts a new undo step even when it asks to coalesce (the caret moved, a pause).
    public func breakUndoCoalescing() { coalescible = false }

    /// Undoes this model's newest step still in the stack; every observer is told. The selection the step's text took.
    @discardableResult
    public func undo() -> EditorSelection? { step(from: \.undoStack, to: \.redoStack, origin: .undo) }

    @discardableResult
    public func redo() -> EditorSelection? { step(from: \.redoStack, to: \.undoStack, origin: .redo) }

    private func step(
        from source: ReferenceWritableKeyPath<EditorSession, [[TextOp]]>,
        to target: ReferenceWritableKeyPath<EditorSession, [[TextOp]]>,
        origin: EditorTextChange.Origin
    ) -> EditorSelection? {
        guard canEdit else { return nil }
        coalescible = false
        while let ops = self[keyPath: source].popLast() {
            let before = text
            guard !ops.isEmpty, let after = try? TextOT.apply(ops, to: before), after.utf8.count <= EditorLimits.maxBytes,
                  let inverse = try? TextOT.invert(ops, appliedTo: before) else { continue }
            applyOwn(ops, giving: after, origin: origin, skipping: nil)
            self[keyPath: target].append(inverse)
            refreshUndo()
            flush()
            let last = ops[ops.count - 1]
            return EditorSelection(location: last.offset, length: last.text.utf16.count)
        }
        refreshUndo()
        return nil
    }

    /// A local op (edit, undo, redo): applies it, queues it, carries both stacks through it.
    private func applyOwn(_ ops: [TextOp], giving after: String, origin: EditorTextChange.Origin, skipping observer: EditorObserverID?) {
        let author = held?.author ?? Self.localAuthor
        text = after
        queued += ops
        if queued.count > Self.maxQueuedOps { queued = TextOT.diff(from: queuedBase(), to: text) }
        transformStacks(through: ops, by: author)
        hasPendingEdits = true
        refreshSaveReport()
        notify(EditorTextChange(ops: ops, origin: origin), skipping: observer)
    }

    /// The text `queued` applies to.
    private func queuedBase() -> String {
        guard let inFlight, let base = try? TextOT.apply(inFlight, to: confirmedText) else { return confirmedText }
        return base
    }

    private static let localAuthor = TextAuthor("local")

    private func pushUndo(_ inverse: [TextOp]) {
        undoStack.append(inverse)
        if undoStack.count > Self.maxUndoDepth { undoStack.removeFirst(undoStack.count - Self.maxUndoDepth) }
    }

    /// Carries every undo and redo step through `ops` (by `author`); a step that can't be carried is dropped.
    private func transformStacks(through ops: [TextOp], by author: TextAuthor) {
        let me = held?.author ?? Self.localAuthor
        func carry(_ steps: [[TextOp]]) -> [[TextOp]] {
            steps.compactMap { try? TextOT.transform($0, by: me, ops, by: author).0 }
        }
        undoStack = carry(undoStack)
        redoStack = carry(redoStack)
    }

    private func refreshUndo() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    private func notify(_ change: EditorTextChange, skipping observer: EditorObserverID? = nil) {
        guard !change.ops.isEmpty else { return }
        reportedSelection = reportedSelection?.mapped(through: change.ops)
        for (id, handler) in observers where id != observer { handler(change) }
    }

    // MARK: Selection (#1174)

    /// The person's caret or selection in this file (`text` units) moved, or its editor gained focus: the daemon keeps it
    /// for agents (`editor.selection`; the newest report across the session is the person's current one). Sent only
    /// while no local edit is pending (its offsets must match the daemon's revision), one at a time, newest wins; a
    /// reopen sends it again.
    public func reportSelection(_ selection: EditorSelection) {
        reportedSelection = selection
        selectionUnsent = true
        sendSelection()
    }

    private func sendSelection() {
        guard selectionUnsent, selectTask == nil, !stopping, let selection = reportedSelection, phase == .open, !reopenRequested,
              let held, inFlight == nil, queued.isEmpty else { return }
        selectionUnsent = false
        let length = text.utf16.count
        let location = min(selection.location, length)
        let params = EditorSelectParams(
            sessionID: key.session, bufferID: held.bufferID, epoch: held.epoch, revision: confirmedRevision, location: location,
            length: min(selection.length, length - location)
        )
        let source = held.source
        let current = generation
        selectTask = Task { [weak self] in
            var failure: (any Error)?
            do { try await source.selectEditor(params) } catch { failure = error }
            guard let self else { return }
            selectTask = nil
            if let failure { selectFailed(failure, generation: current) }
            sendSelection()
        }
    }

    /// A report refused `notFound` (the buffer was reloaded, or its revision is past the daemon's history) reopens, and
    /// the new hold gets it again (`adopt`); a lost connection reopens by itself. Other refusals aren't retried (no loop).
    private func selectFailed(_ error: any Error, generation current: Int) {
        guard current == generation, (error as? ProtocolError)?.code == .notFound else { return }
        requestReopen()
    }

    // MARK: Sending

    /// Sends the queued ops as the one edit in flight, when none is and the buffer takes edits.
    private func flush() {
        guard inFlight == nil, !queued.isEmpty, phase == .open, isEditable, let held, !reopenRequested else { return }
        // Transformed ops may split a `\r\n` the daemon refuses from an author: the same change as a diff never does.
        var ops = queued
        if (try? TextOT.validate(ops, in: confirmedText)) == nil { ops = TextOT.diff(from: confirmedText, to: text) }
        queued = []
        inFlight = ops
        inFlightFate = .pending
        let params = EditorEditParams(
            sessionID: key.session, bufferID: held.bufferID, epoch: held.epoch, baseRevision: confirmedRevision, ops: ops
        )
        editSequence += 1
        let sequence = editSequence
        editTask = Task { [weak self] in
            do {
                _ = try await held.source.editEditor(params)
                self?.editAnswered(sequence)
            } catch {
                self?.editFailed(error, sequence)
            }
        }
    }

    private func editAnswered(_ sequence: Int) {
        guard sequence == editSequence, inFlight != nil else { return }
        inFlightFate = .applied
    }

    private func editFailed(_ error: any Error, _ sequence: Int) {
        guard sequence == editSequence, inFlight != nil, let error = error as? ProtocolError else { return }
        // Refused (reloaded buffer, read-only, ops that don't fit): never applied.
        inFlightFate = .refused
        guard resending else {
            requestReopen()
            return
        }
        // The reopened buffer refused the merged edits too: drop them rather than loop.
        droppedEdits = error
        resending = false
        let local = text
        inFlight = nil
        queued = []
        text = confirmedText
        hasPendingEdits = false
        refreshSaveReport()
        let ops = TextOT.diff(from: local, to: text)
        transformStacks(through: ops, by: .disk)
        refreshUndo()
        notify(EditorTextChange(ops: ops, origin: .rebased))
        drainSignal?.yield()
    }

    // MARK: Pushes

    private func handle(_ event: EditorEvent, generation current: Int) {
        guard current == generation, !reopenRequested, let held else { return }
        switch event {
        case .ops(let push):
            guard push.epoch == held.epoch, push.revision > confirmedRevision else { return }
            delivered = true
            // A gap (never in revision order on one hold): rebase from a fresh open.
            guard push.revision == confirmedRevision + 1 else { return requestReopen() }
            if push.author == held.author {
                acknowledge(push)
            } else {
                applyForeign(push, me: held.author)
            }
        case .state(let state):
            guard state.epoch == held.epoch else { return }
            delivered = true
            // `closed` ends the stream right after: the run loop reopens.
            guard state.closed != true else { return }
            isEditable = state.editable
            readOnlyReason = state.editable ? nil : state.reason
            flush()
        case .saved(let saved):
            guard saved.epoch == held.epoch else { return }
            delivered = true
            diskRevision = max(diskRevision ?? saved.revision, saved.revision)
            saveFailure = saved.failure
        }
        refreshSaveReport()
        sendSelection()
    }

    /// Saved = nothing unacknowledged and the daemon has the confirmed revision on disk.
    private func refreshSaveReport() {
        let report = diskRevision.map {
            EditorSaveReport(saved: !hasPendingEdits && $0 >= confirmedRevision, failure: saveFailure)
        }
        if report != saveReport { saveReport = report }
    }

    private func acknowledge(_ push: EditorOps) {
        guard let sent = inFlight, let next = try? TextOT.apply(push.ops, to: confirmedText) else { return requestReopen() }
        let expected = try? TextOT.apply(sent, to: confirmedText)
        confirmedText = next
        confirmedRevision = push.revision
        inFlight = nil
        // The daemon applied something else than what this model shows: rebase from a fresh open.
        guard expected == next else { return requestReopen() }
        resending = false
        hasPendingEdits = !queued.isEmpty
        flush()
        if !hasPendingEdits { drainSignal?.yield() }
    }

    private func applyForeign(_ push: EditorOps, me: TextAuthor) {
        do {
            var incoming = push.ops
            var flight = inFlight
            if let sent = flight { (flight, incoming) = try TextOT.transform(sent, by: me, incoming, by: push.author) }
            var pending = queued
            if !pending.isEmpty { (pending, incoming) = try TextOT.transform(pending, by: me, incoming, by: push.author) }
            let nextConfirmed = try TextOT.apply(push.ops, to: confirmedText)
            let nextText = try TextOT.apply(incoming, to: text)
            confirmedText = nextConfirmed
            confirmedRevision = push.revision
            inFlight = flight
            queued = pending
            text = nextText
            transformStacks(through: incoming, by: push.author)
            refreshUndo()
            notify(EditorTextChange(ops: incoming, origin: .remote(push.author)))
        } catch {
            requestReopen()
        }
    }

    // MARK: Opening

    /// Ends the current stream; the run loop opens again at once and merges.
    private func requestReopen() {
        reopenRequested = true
        pump?.cancel()
    }

    /// What the run loop does after one open.
    private enum Step { case again, backoff, done }

    private func run() async {
        var attempt = 0
        var quietEnds = 0
        while !Task.isCancelled {
            await hold.join()
            if Task.isCancelled { return }
            var step = Step.backoff
            if let source = provider() { step = await openAndFollow(source, quietEnds: &quietEnds) }
            switch step {
            case .done: return
            case .again:
                attempt = 0
                continue
            case .backoff: break
            }
            if Task.isCancelled { return }
            if loaded { phase = .reconnecting }
            attempt += 1
            do { try await clock.sleep(for: backoff.delay(forAttempt: attempt)) } catch { return }
        }
    }

    /// One open, then its stream until it ends.
    private func openAndFollow(_ source: any EditorSource, quietEnds: inout Int) async -> Step {
        // An edit of the hold being replaced answers first: its fate decides the merge.
        if let editTask { await Self.wait(for: editTask) }
        if Task.isCancelled { return .done }
        // `reopenRequested` stays set until `adopt`: nothing is sent on the hold being replaced.
        let unlocking = wantsUnlock
        let opening: EditorOpening
        do {
            opening = try await source.openEditor(session: key.session, path: key.path, unlock: unlocking)
        } catch {
            return await refused(error)
        }
        if Task.isCancelled {
            if let buffer = opening.opened.buffer {
                let session = key.session
                Task { try? await source.closeEditor(session: session, bufferID: buffer.bufferID) }
            }
            return .done
        }
        guard let buffer = opening.opened.buffer, let events = opening.events else {
            phase = .previewOnly(opening.opened.reason)
            return .done
        }
        if unlocking { wantsUnlock = false }
        adopt(buffer, opened: opening.opened, from: source)
        // "Edit anyway" asked during this open: open again with it.
        if wantsUnlock { reopenRequested = true }
        await follow(events)
        if Task.isCancelled { return .done }
        if reopenRequested { return .again }
        quietEnds = delivered ? 0 : quietEnds + 1
        phase = .reconnecting
        return quietEnds <= Self.maxQuietReopens ? .again : .backoff
    }

    /// A failed open: retried after the backoff, or the end of trying.
    private func refused(_ error: any Error) async -> Step {
        guard let error = error as? ProtocolError else { return error is CancellationError ? .done : .backoff }
        switch error.code {
        case .notSubscribed:
            await hold.rejoin()
            return .backoff
        case .unsupported:
            phase = .unsupported
            return .done
        case .internalError:
            return .backoff
        case .notFound where loaded:
            // A file it held is gone (deleted, mid write-then-rename elsewhere): shown read-only, unsent edits kept,
            // opened again after the backoff until it is back.
            isEditable = false
            readOnlyReason = .deleted
            return .backoff
        default:
            // Refused before anything was shown: no retrying. After: retried (a cap, a moment's refusal).
            guard !loaded else { return .backoff }
            phase = .failed(error)
            return .done
        }
    }

    private func follow(_ events: AsyncStream<EditorEvent>) async {
        // Asked during the open (an edit's refusal, unlock): straight to the next open.
        guard !reopenRequested else { return }
        let current = generation
        let task = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                self.handle(event, generation: current)
            }
        }
        pump = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        pump = nil
    }

    /// A fresh hold: the first load shows the buffer; later ones merge it with the local edits the daemon hasn't
    /// acknowledged (three-way, from the last text both sides shared) and resend them as one edit.
    private func adopt(_ buffer: EditorBuffer, opened: EditorOpened, from source: any EditorSource) {
        generation += 1
        reopenRequested = false
        delivered = false
        let local = text
        var outgoing: [TextOp] = []
        var merged = buffer.text
        if loaded {
            let ancestor = sharedAncestor(with: buffer.text)
            let mine = TextOT.diff(from: ancestor, to: local)
            let theirs = TextOT.diff(from: ancestor, to: buffer.text)
            if let (carried, _) = try? TextOT.transform(mine, by: buffer.author, theirs, by: .disk),
               let result = try? TextOT.apply(carried, to: buffer.text) {
                outgoing = carried
                merged = result
            } else {
                // Can't carry them (never for diffs): the person's text wins whole.
                outgoing = TextOT.diff(from: buffer.text, to: local)
                merged = local
            }
        }
        held = Held(source: source, bufferID: buffer.bufferID, epoch: buffer.epoch, author: buffer.author)
        confirmedText = buffer.text
        confirmedRevision = buffer.revision
        inFlight = nil
        editTask = nil
        editSequence += 1
        queued = outgoing
        resending = !outgoing.isEmpty
        hasPendingEdits = !outgoing.isEmpty
        diskRevision = buffer.savedRevision
        saveFailure = buffer.saveFailure
        refreshSaveReport()
        text = merged
        isEditable = opened.editable
        readOnlyReason = opened.editable ? nil : opened.reason
        lineEnding = buffer.lineEnding
        hasBOM = buffer.bom == true
        phase = .open
        if loaded {
            let ops = TextOT.diff(from: local, to: merged)
            transformStacks(through: ops, by: .disk)
            refreshUndo()
            notify(EditorTextChange(ops: ops, origin: .rebased))
        } else {
            loaded = true
            notify(EditorTextChange(ops: [TextOp(offset: 0, length: local.utf16.count, text: merged)], origin: .loaded))
        }
        flush()
        if !hasPendingEdits { drainSignal?.yield() }
        // The new hold knows no selection yet.
        if reportedSelection != nil { selectionUnsent = true }
        sendSelection()
    }

    /// The last text this model and the daemon shared: the confirmed text, or that plus the edit in flight when the daemon
    /// applied it (known from its answer; unknown after a lost connection: whichever is nearer the fresh text).
    private func sharedAncestor(with fresh: String) -> String {
        guard let inFlight, inFlightFate != .refused, let landed = try? TextOT.apply(inFlight, to: confirmedText) else {
            return confirmedText
        }
        if inFlightFate == .applied { return landed }
        return Self.cost(TextOT.diff(from: landed, to: fresh)) < Self.cost(TextOT.diff(from: confirmedText, to: fresh))
            ? landed : confirmedText
    }

    private static func cost(_ ops: [TextOp]) -> Int { ops.reduce(0) { $0 + $1.length + $1.text.utf16.count } }

    // MARK: Waiting

    /// Returns once no local edit is pending (or the wait is cancelled).
    private func drained() async {
        guard hasPendingEdits else { return }
        let (signal, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        drainSignal = continuation
        for await _ in signal where !hasPendingEdits { break }
        drainSignal = nil
    }

    /// Waits for `task` unless the caller is cancelled first (a hung request never holds `stop`).
    private static func wait(for task: Task<Void, Never>) async {
        let (done, signal) = AsyncStream.makeStream(of: Void.self)
        let watcher = Task {
            await task.value
            signal.finish()
        }
        for await _ in done {}
        watcher.cancel()
    }

    /// Runs `work`, giving up on it after `farewellLimit`.
    private func bounded(_ work: @escaping @MainActor () async -> Void) async {
        let clock = clock
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await work() }
            group.addTask { try? await clock.sleep(for: Self.farewellLimit) }
            await group.next()
            group.cancelAll()
        }
    }
}

extension EditorSession: FollowingSession {}

public typealias EditorSessionRegistry = RefCountedSessions<FilePreviewKey, EditorSession>

extension RefCountedSessions where Key == FilePreviewKey, Session == EditorSession {
    /// Editors over `store`'s current connection, each holding its session's topic while it runs. No warm capacity: a
    /// closed tab lets go of its buffer at once (the daemon caps buffers per connection and saves on the last close).
    public convenience init(store: DaemonStore) {
        self.init { key in EditorSession(key: key, source: { store.client }, topic: SessionTopic(store, session: key.session)) }
    }
}
