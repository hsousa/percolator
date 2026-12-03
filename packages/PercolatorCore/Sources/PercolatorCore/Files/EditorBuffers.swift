import Foundation
import os
import PercolatorProtocol

/// What one `editor.open` holder receives.
enum EditorPush: Sendable, Equatable {
    case ops(EditorOps)
    case state(EditorState)
    case saved(EditorSaved)
}

/// `editor.open`'s outcome: the answer, and (when a buffer is held) the holder id and its pushes.
struct EditorHold: Sendable {
    let opened: EditorOpened
    let holder: UInt64?
    let pushes: AsyncStream<EditorPush>?
}

/// Daemon-owned editor buffers (#1168, ADR 0038): one per (session, canonical path), shared by every holder (a client's
/// `editor.open`). Edits are transformed (`TextOT`) against the revisions after their base, applied, and pushed to every
/// holder in revision order. Autosave writes in place (`EditorDisk.write`) `debounce` after the last edit, and at once on
/// the last close, a session's end and shutdown, only when the text differs from what was last read or written. A change
/// on disk (`FileFollowers`) is diffed against that text and merged as ops from `TextAuthor.disk`; autosave never writes
/// text the buffer only received from disk.
///
/// File I/O never runs on the actor: each buffer has one serial I/O chain (`Buffer.io`), so a save and a disk read never
/// overlap, and every step after an await re-finds its buffer by key and generation (a dropped buffer is never written).
actor EditorBuffers {
    static let debounce: Duration = .seconds(1)
    /// A failed write (disk full, volume gone) is tried again after this, edits or not (#1204).
    static let retryAfterFailure: Duration = .seconds(10)
    /// Revisions kept for transforming late edits; an edit based before them is `notFound` (the client reopens).
    static let maxHistory = 256
    /// Pushes waiting for one holder; past it the holder is dropped (closed) and must reopen.
    static let maxQueuedPushes = 1024
    /// The tie-break author of the buffer's unsaved edits when a disk change is merged.
    private static let unsavedAuthor = TextAuthor("buffer")
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "editor")

    private struct Key: Hashable {
        let session: SessionID
        let path: String
    }

    private struct Entry {
        let revision: Int
        let ops: [TextOp]
        let author: TextAuthor
        /// Undoes `ops`: turns the text at `revision` back into the text at `revision - 1`.
        let inverse: [TextOp]
    }

    /// A holder's reported caret/selection (#1174), carried through every later revision; `sequence` orders reports
    /// across the daemon (the newest is the person's current one).
    private struct Selection {
        var location: Int
        var length: Int
        let sequence: UInt64
    }

    private struct SaveOutcome: Equatable {
        let revision: Int
        let failure: String?
    }

    private final class Buffer {
        let key: Key
        let generation: UInt64
        let url: URL
        let path: String
        let bufferID: String
        let epoch = UUID().uuidString
        let lineEnding: EditorLineEnding
        var text: String
        var revision = 0
        var history: [Entry] = []
        /// The text last read from or written to disk (BOM excluded), and that file's stamp (nil: missing).
        var diskText: String
        var stamp: String?
        var bom: Bool
        var writable: Bool
        let inside: Bool
        var unlocked: Bool
        /// Why the file on disk can't be written now (deleted, grew too large, turned binary).
        var diskReason: EditorReadOnlyReason?
        /// The editability last pushed.
        var publishedReason: EditorReadOnlyReason?
        /// The newest revision known to be on disk (#1204).
        var savedRevision = 0
        /// Why the last write failed (`EditorDisk.failureReason`); nil once one lands. While set, a save writes even text
        /// equal to `diskText` (the failed write may have cut the file short).
        var saveFailure: String?
        /// The save outcome last pushed.
        var publishedSave = SaveOutcome(revision: 0, failure: nil)
        var holders: [UInt64: AsyncStream<EditorPush>.Continuation] = [:]
        /// Holders' selections (#1174); a holder let go takes its selection with it.
        var selections: [UInt64: Selection] = [:]
        var autosave: Task<Void, Never>?
        /// Flushes queued on `io` that haven't started: a read landing ahead of one schedules no autosave (#1226).
        var queuedFlushes = 0
        var io: Task<Void, Never>?
        var follow: Task<Void, Never>?
        /// Its session is ending or the daemon is stopping: the final flush took the text, so edits are refused.
        var closing = false

        init(key: Key, generation: UInt64, url: URL, path: String, bufferID: String, read: (text: String, bom: Bool, stamp: String, writable: Bool), inside: Bool, unlocked: Bool) {
            self.key = key
            self.generation = generation
            self.url = url
            self.path = path
            self.bufferID = bufferID
            text = read.text
            diskText = read.text
            stamp = read.stamp
            bom = read.bom
            writable = read.writable
            self.inside = inside
            self.unlocked = unlocked
            lineEnding = EditorDisk.dominantLineEnding(read.text)
        }

        var reason: EditorReadOnlyReason? {
            if let diskReason { return diskReason }
            if !writable { return .noWritePermission }
            if !inside, !unlocked { return .outsideWorkspace }
            return nil
        }
    }

    private let clock: any Clock<Duration>
    private let debounce: Duration
    private let followers: FileFollowers
    private let writer: @Sendable (URL, String, Bool, String?) -> EditorDisk.Written
    /// Test seam: runs (on the I/O chain) before each write.
    private let beforeSave: (@Sendable () async -> Void)?
    private var buffers: [Key: Buffer] = [:]
    private var keysByID: [String: Key] = [:]
    private var holderKeys: [UInt64: Key] = [:]
    private var nextHolder: UInt64 = 1
    private var nextGeneration: UInt64 = 1
    private var nextSelection: UInt64 = 1
    private var saving = 0
    private var ioSteps = 0
    private var diskReadCount = 0
    private var shuttingDown = false

    /// `writer` and `beforeSave` are test seams (a failing volume, a write held mid-flush).
    init(
        clock: any Clock<Duration> = ContinuousClock(), debounce: Duration = EditorBuffers.debounce, followers: FileFollowers = FileFollowers(),
        writer: @escaping @Sendable (URL, String, Bool, String?) -> EditorDisk.Written = { EditorDisk.write($0, text: $1, bom: $2, expected: $3) },
        beforeSave: (@Sendable () async -> Void)? = nil
    ) {
        self.clock = clock
        self.debounce = debounce
        self.followers = followers
        self.writer = writer
        self.beforeSave = beforeSave
    }

    // MARK: Open

    /// Holds the buffer for `url` (canonical, in the session's read scope; `inside` the workspace or not), loading it on
    /// first open with `load` (the caller's deadline; default: a plain `EditorDisk.read`). `path` (as the client sent it)
    /// is only for messages. `unlock` makes an outside file editable for every holder.
    func open(
        session: SessionID, url: URL, path: String, inside: Bool, unlock: Bool,
        load: (@Sendable () async throws -> EditorDisk.Read)? = nil
    ) async throws -> EditorHold {
        guard !shuttingDown else { throw Self.stopping }
        let key = Key(session: session, path: FileFollowers.key(url))
        if buffers[key] == nil {
            let read = try await (load ?? { try await BlockingIO.run { try EditorDisk.read(url, path: path) } })()
            guard !shuttingDown else { throw Self.stopping }
            if buffers[key] == nil {
                switch read {
                case .readOnly(let reason, _):
                    return EditorHold(opened: EditorOpened(editable: false, reason: reason, buffer: nil), holder: nil, pushes: nil)
                case let .text(text, bom, stamp, writable):
                    create(key, url: url, path: path, read: (text, bom, stamp, writable), inside: inside, unlocked: unlock)
                }
            }
        }
        guard let buffer = buffers[key], !buffer.closing else { throw Self.stopping }
        if unlock, !buffer.unlocked {
            buffer.unlocked = true
            publishState(buffer)
        }
        let holder = nextHolder
        nextHolder += 1
        let (stream, continuation) = AsyncStream.makeStream(of: EditorPush.self, bufferingPolicy: .bufferingOldest(Self.maxQueuedPushes))
        buffer.holders[holder] = continuation
        holderKeys[holder] = key
        continuation.onTermination = { [weak self] _ in
            Task { await self?.release(holder: holder) }
        }
        let snapshot = EditorBuffer(
            bufferID: buffer.bufferID, epoch: buffer.epoch, revision: buffer.revision, text: buffer.text, author: Self.author(holder),
            lineEnding: buffer.lineEnding, bom: buffer.bom, savedRevision: buffer.savedRevision, saveFailure: buffer.saveFailure
        )
        let reason = buffer.reason
        return EditorHold(opened: EditorOpened(editable: reason == nil, reason: reason, buffer: snapshot), holder: holder, pushes: stream)
    }

    private func create(_ key: Key, url: URL, path: String, read: (text: String, bom: Bool, stamp: String, writable: Bool), inside: Bool, unlocked: Bool) {
        let bufferID = UUID().uuidString
        let generation = nextGeneration
        nextGeneration += 1
        let buffer = Buffer(key: key, generation: generation, url: url, path: path, bufferID: bufferID, read: read, inside: inside, unlocked: unlocked)
        buffer.publishedReason = buffer.reason
        buffers[key] = buffer
        keysByID[bufferID] = key
        let followers = followers
        buffer.follow = Task { [weak self] in
            let changes = await followers.follow(url, session: key.session)
            // A change between the first read and the follow's start: read once more (a no-op when nothing changed).
            await self?.checkDisk(key, generation)
            for await _ in changes {
                await self?.checkDisk(key, generation)
            }
        }
    }

    private static func author(_ holder: UInt64) -> TextAuthor { TextAuthor("c\(holder)") }

    private static let stopping = ProtocolError(code: .internalError, message: "percolatord is shutting down")

    // MARK: Edit

    /// Applies `params.ops` (authored against `baseRevision`) for `holder`: the revision it became. Unknown buffer, another
    /// epoch, a holder not holding it, or a base older than the kept history: `notFound` (reopen). Read-only buffer, bad
    /// ops, a base ahead of the buffer or text past `EditorLimits.maxBytes`: `invalidRequest`.
    func edit(_ params: EditorEditParams, holder: UInt64) throws -> Int {
        guard let key = keysByID[params.bufferID], let buffer = buffers[key], key.session == params.sessionID,
              buffer.epoch == params.epoch, buffer.holders[holder] != nil, !buffer.closing else {
            throw ProtocolError(code: .notFound, message: "This file was reloaded; open it again")
        }
        if let reason = buffer.reason { throw ProtocolError(code: .invalidRequest, message: Self.readOnlyMessage(reason)) }
        guard params.baseRevision <= buffer.revision else {
            throw ProtocolError(code: .invalidRequest, message: "That edit is ahead of the file")
        }
        let later = buffer.history.filter { $0.revision > params.baseRevision }
        guard later.count == buffer.revision - params.baseRevision else {
            throw ProtocolError(code: .notFound, message: "That edit is too far behind; open the file again")
        }
        guard !params.ops.isEmpty else { return buffer.revision }
        let author = Self.author(holder)
        var ops = params.ops
        do {
            // Checked against the text it was typed on (no CRLF split there), then carried through every later revision.
            var base = buffer.text
            for entry in later.reversed() { base = try TextOT.apply(entry.inverse, to: base) }
            try TextOT.validate(ops, in: base)
            for entry in later { ops = try TextOT.transform(ops, by: author, entry.ops, by: entry.author).0 }
            let next = try TextOT.apply(ops, to: buffer.text)
            guard next.utf8.count <= EditorLimits.maxBytes else {
                throw ProtocolError(code: .invalidRequest, message: "The file would be too large to edit")
            }
            try commit(buffer, ops: ops, author: author, next: next)
        } catch let error as ProtocolError {
            throw error
        } catch {
            throw ProtocolError(code: .invalidRequest, message: "That edit doesn't fit the file (\(error))")
        }
        scheduleAutosave(buffer)
        return buffer.revision
    }

    /// `editor.saveCopy` (#1175): the buffer's text and BOM, for `holder` only (anyone else, or an unknown buffer of
    /// another session: `notFound`). Any editability: a copy is how a read-only file gets edited.
    func copySource(_ target: EditorBufferTarget, holder: UInt64) throws -> (text: String, bom: Bool) {
        guard let key = keysByID[target.bufferID], let buffer = buffers[key], key.session == target.sessionID,
              buffer.holders[holder] != nil else {
            throw ProtocolError(code: .notFound, message: "This file isn't open for editing")
        }
        return (buffer.text, buffer.bom)
    }

    // MARK: Selections (#1174)

    /// `editor.select`: `holder`'s caret/selection at `params.revision`, carried to the current revision and kept as the
    /// newest report. Refusals as `edit` (`notFound` = reopen; a revision ahead of the buffer `invalidRequest`); a range
    /// past the text clamps. Read-only buffers take selections too.
    func select(_ params: EditorSelectParams, holder: UInt64) throws {
        guard let key = keysByID[params.bufferID], let buffer = buffers[key], key.session == params.sessionID,
              buffer.epoch == params.epoch, buffer.holders[holder] != nil else {
            throw ProtocolError(code: .notFound, message: "This file was reloaded; open it again")
        }
        guard params.revision <= buffer.revision else {
            throw ProtocolError(code: .invalidRequest, message: "That selection is ahead of the file")
        }
        let later = buffer.history.filter { $0.revision > params.revision }
        guard later.count == buffer.revision - params.revision else {
            throw ProtocolError(code: .notFound, message: "That selection is too far behind; open the file again")
        }
        var selection = Selection(location: params.location, length: params.length, sequence: nextSelection)
        nextSelection += 1
        for entry in later { selection = Self.mapped(selection, through: entry.ops) }
        let count = buffer.text.utf16.count
        selection.location = min(selection.location, count)
        selection.length = min(selection.length, count - selection.location)
        buffer.selections[holder] = selection
    }

    /// `editor.selection`: `session`'s selections, newest report first (that one `current`), at most
    /// `EditorSelections.maxSelections`.
    func selections(session: SessionID) -> EditorSelections {
        var found: [(sequence: UInt64, info: EditorSelectionInfo)] = []
        for buffer in buffers.values where buffer.key.session == session {
            let units = Array(buffer.text.utf16)
            // Never inside a surrogate pair (the text would read U+FFFD): an edge there moves to the pair's start.
            func edge(_ offset: Int) -> Int {
                let clamped = min(offset, units.count)
                guard clamped > 0, clamped < units.count, UTF16.isTrailSurrogate(units[clamped]),
                      UTF16.isLeadSurrogate(units[clamped - 1]) else { return clamped }
                return clamped - 1
            }
            for selection in buffer.selections.values {
                let location = edge(selection.location)
                let end = max(location, edge(selection.location + selection.length))
                let (text, truncated) = EditorSelectionInfo.cut(String(decoding: units[location..<end], as: UTF16.self))
                found.append((selection.sequence, EditorSelectionInfo(
                    path: buffer.path, revision: buffer.revision, location: location, length: end - location,
                    range: EditorLineRange(location: location, length: end - location, in: buffer.text), text: text, truncated: truncated
                )))
            }
        }
        var infos = found.sorted { $0.sequence > $1.sequence }.prefix(EditorSelections.maxSelections).map(\.info)
        if !infos.isEmpty { infos[0].current = true }
        return EditorSelections(selections: infos)
    }

    private static func mapped(_ selection: Selection, through ops: [TextOp]) -> Selection {
        let start = TextOT.map(selection.location, through: ops)
        let end = TextOT.map(selection.location + selection.length, through: ops)
        return Selection(location: start, length: max(0, end - start), sequence: selection.sequence)
    }

    private static func readOnlyMessage(_ reason: EditorReadOnlyReason) -> String {
        switch reason {
        case .deleted: "This file was deleted"
        case .noWritePermission: "Percolator can't write this file"
        case .outsideWorkspace: "This file is outside the workspace"
        case .tooLarge: "This file is too large to edit"
        case .binary, .notUTF8, .unknown: "This file can't be edited as text"
        }
    }

    /// Applies `ops` (already turning `buffer.text` into `next`) as the next revision and pushes it to every holder.
    private func commit(_ buffer: Buffer, ops: [TextOp], author: TextAuthor, next: String) throws {
        let inverse = try TextOT.invert(ops, appliedTo: buffer.text)
        buffer.text = next
        buffer.revision += 1
        buffer.history.append(Entry(revision: buffer.revision, ops: ops, author: author, inverse: inverse))
        for (holder, selection) in buffer.selections {
            buffer.selections[holder] = Self.mapped(selection, through: ops)
        }
        if buffer.history.count > Self.maxHistory { buffer.history.removeFirst(buffer.history.count - Self.maxHistory) }
        push(.ops(EditorOps(
            sessionID: buffer.key.session, bufferID: buffer.bufferID, epoch: buffer.epoch, revision: buffer.revision, ops: ops, author: author
        )), to: buffer)
    }

    /// A holder whose queue is full is dropped: its stream ends (its client reopens) and the ending releases it, which
    /// lets go of the buffer like a close when it was the last holder (`holderKeys` stays until then).
    private func push(_ push: EditorPush, to buffer: Buffer) {
        for (holder, continuation) in buffer.holders {
            if case .dropped = continuation.yield(push) {
                buffer.holders[holder] = nil
                buffer.selections[holder] = nil
                continuation.finish()
            }
        }
    }

    private func publishState(_ buffer: Buffer) {
        let reason = buffer.reason
        guard reason != buffer.publishedReason else { return }
        buffer.publishedReason = reason
        push(.state(EditorState(
            sessionID: buffer.key.session, bufferID: buffer.bufferID, epoch: buffer.epoch, editable: reason == nil, reason: reason
        )), to: buffer)
    }

    /// Pushes the save outcome when it changed; text equal to the file (and no failed write) is on disk at its revision.
    private func publishSaved(_ buffer: Buffer) {
        if buffer.saveFailure == nil, buffer.text == buffer.diskText { buffer.savedRevision = buffer.revision }
        let outcome = SaveOutcome(revision: buffer.savedRevision, failure: buffer.saveFailure)
        guard outcome != buffer.publishedSave else { return }
        buffer.publishedSave = outcome
        push(.saved(EditorSaved(
            sessionID: buffer.key.session, bufferID: buffer.bufferID, epoch: buffer.epoch, revision: outcome.revision, failure: outcome.failure
        )), to: buffer)
    }

    // MARK: Close

    /// `editor.close`: lets go of `holder`'s hold; the last holder's close waits for the flush, then drops the buffer.
    func close(_ target: EditorBufferTarget, holder: UInt64) async {
        if let key = holderKeys[holder] {
            guard key.session == target.sessionID, buffers[key]?.bufferID == target.bufferID else { return }
            await release(holder: holder)
        } else if let key = keysByID[target.bufferID], key.session == target.sessionID, let buffer = buffers[key] {
            // Already let go (its stream ended first, which releases it too): wait for the flush that release queued.
            await serially(buffer) { _ in }
        }
    }

    /// Lets go of `holder` (its connection closed, or its stream ended); idempotent.
    func release(holder: UInt64) async {
        guard let key = holderKeys.removeValue(forKey: holder), let buffer = buffers[key] else { return }
        buffer.holders.removeValue(forKey: holder)?.finish()
        buffer.selections[holder] = nil
        guard buffer.holders.isEmpty else { return }
        await flush(buffer)
        // Reopened meanwhile: kept.
        guard buffers[key] === buffer, buffer.holders.isEmpty else { return }
        drop(buffer)
    }

    private func drop(_ buffer: Buffer) {
        guard buffers[buffer.key] === buffer else { return }
        buffers[buffer.key] = nil
        keysByID[buffer.bufferID] = nil
        buffer.autosave?.cancel()
        buffer.follow?.cancel()
        let reason = buffer.reason
        for (holder, continuation) in buffer.holders {
            holderKeys[holder] = nil
            continuation.yield(.state(EditorState(
                sessionID: buffer.key.session, bufferID: buffer.bufferID, epoch: buffer.epoch, editable: false, reason: reason, closed: true
            )))
            continuation.finish()
        }
        buffer.holders = [:]
        buffer.selections = [:]
    }

    /// Ends `session`'s buffers (archived, removed): each flushed, then closed for its holders. Edits stop first: one
    /// arriving during the flush would never reach disk.
    func end(session: SessionID) async {
        await close(buffers.values.filter { $0.key.session == session })
    }

    /// Daemon stopping: every buffer flushed and closed; later opens fail.
    func shutdown() async {
        shuttingDown = true
        await close(Array(buffers.values))
    }

    private func close(_ closing: [Buffer]) async {
        for buffer in closing { buffer.closing = true }
        for buffer in closing {
            await flush(buffer)
            drop(buffer)
        }
    }

    /// Sessions holding a buffer (archive sweeps).
    func sessions() -> Set<SessionID> { Set(buffers.keys.map(\.session)) }

    // MARK: Autosave

    private func scheduleAutosave(_ buffer: Buffer, after delay: Duration? = nil) {
        buffer.autosave?.cancel()
        let key = buffer.key, generation = buffer.generation, clock = clock, delay = delay ?? debounce
        buffer.autosave = Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            await self?.autosaveDue(key, generation)
        }
    }

    private func autosaveDue(_ key: Key, _ generation: UInt64) async {
        guard let buffer = buffer(key, generation) else { return }
        buffer.autosave = nil
        await flush(buffer)
    }

    /// Writes the buffer now if it has unsaved text (after any I/O already queued).
    private func flush(_ buffer: Buffer) async {
        buffer.autosave?.cancel()
        buffer.autosave = nil
        let key = buffer.key, generation = buffer.generation
        buffer.queuedFlushes += 1
        await serially(buffer) { editors in
            await editors.flushStarted(key, generation)
            await editors.save(key, generation)
        }
    }

    private func flushStarted(_ key: Key, _ generation: UInt64) {
        buffer(key, generation)?.queuedFlushes -= 1
    }

    /// Runs `work` after the buffer's queued I/O; returns once it ran.
    private func serially(_ buffer: Buffer, _ work: @escaping @Sendable (EditorBuffers) async -> Void) async {
        let previous = buffer.io
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await work(self)
        }
        buffer.io = task
        ioSteps += 1
        await task.value
        ioSteps -= 1
    }

    /// One save (on the I/O chain): only text differing from disk (or after a failed write), only over the file last
    /// read. A file changed since is merged first, then written (at most twice: a file changing on every attempt waits for
    /// the next autosave). Each outcome reaches the holders (`publishSaved`).
    private func save(_ key: Key, _ generation: UInt64) async {
        for _ in 0 ..< 2 {
            guard let buffer = buffer(key, generation), buffer.diskReason == nil, buffer.writable else { return }
            guard buffer.text != buffer.diskText || buffer.saveFailure != nil else { return publishSaved(buffer) }
            let (url, text, bom, expected, revision) = (buffer.url, buffer.text, buffer.bom, buffer.stamp, buffer.revision)
            saving += 1
            await beforeSave?()
            let writer = writer
            let written = await BlockingIO.runToCompletion { writer(url, text, bom, expected) }
            saving -= 1
            guard let current = self.buffer(key, generation) else { return }
            switch written {
            case .written(let stamp):
                current.diskText = text
                current.stamp = stamp
                current.saveFailure = nil
                current.savedRevision = max(current.savedRevision, revision)
                publishSaved(current)
                return
            case .changed:
                await readDisk(key, generation)
            case .gone:
                current.diskReason = .deleted
                current.stamp = nil
                publishState(current)
                return
            case .denied:
                current.writable = false
                publishState(current)
                return
            case let .failed(code, stamp):
                // Maybe cut short (disk full): the file is ours, not an outside change; the next save rewrites it whole.
                current.stamp = stamp ?? current.stamp
                current.saveFailure = EditorDisk.failureReason(code)
                publishSaved(current)
                if current.autosave == nil, !current.closing { scheduleAutosave(current, after: Self.retryAfterFailure) }
                Self.logger.error("Saving \(url.path, privacy: .private) failed: \(String(cString: strerror(code)), privacy: .public)")
                return
            }
        }
    }

    // MARK: Disk changes

    /// The follower saw a change (or a test says so): read the file on the I/O chain and merge.
    private func checkDisk(_ key: Key, _ generation: UInt64) async {
        guard let buffer = buffer(key, generation) else { return }
        await serially(buffer) { await $0.readDisk(key, generation) }
    }

    /// Test hook: as if the follower reported a change to the buffer's file.
    func checkDisk(bufferID: String) async {
        guard let key = keysByID[bufferID], let buffer = buffers[key] else { return }
        await checkDisk(key, buffer.generation)
    }

    /// Reads the file (on the I/O chain) and adopts it: missing or not a regular file -> read-only `deleted`; too large,
    /// binary, not UTF-8 -> read-only with that reason; text -> merged when it differs from the text last read.
    private func readDisk(_ key: Key, _ generation: UInt64) async {
        guard let buffer = buffer(key, generation) else { return }
        let (url, path) = (buffer.url, buffer.path)
        let read = await BlockingIO.runToCompletion { Result { () throws(ProtocolError) in try EditorDisk.read(url, path: path) } }
        diskReadCount += 1
        guard let current = self.buffer(key, generation) else { return }
        switch read {
        case .failure(let error) where error.code == .notFound || error.code == .invalidRequest:
            current.diskReason = .deleted
            current.stamp = nil
        case .failure(let error):
            Self.logger.error("Reading \(url.path, privacy: .private) failed: \(error.message, privacy: .public)")
        case .success(.readOnly(let reason, let stamp)):
            current.diskReason = reason
            current.stamp = stamp
        case let .success(.text(disk, bom, stamp, writable)):
            current.diskReason = nil
            current.writable = writable
            current.bom = bom
            // The same stamp = unchanged since the last read or write (or our own failed write): nothing to merge.
            if stamp != current.stamp {
                if disk != current.diskText { merge(current, disk: disk) }
                current.diskText = disk
            }
            current.stamp = stamp
            // A flush queued behind this read writes the text: no second autosave (#1226).
            if current.text != current.diskText, current.reason == nil, current.autosave == nil, current.queuedFlushes == 0 {
                scheduleAutosave(current)
            }
        }
        publishState(current)
        publishSaved(current)
    }

    /// The disk went from `diskText` to `disk`; the buffer's unsaved edits went from `diskText` to `text`: both kept.
    private func merge(_ buffer: Buffer, disk: String) {
        let unsaved = TextOT.diff(from: buffer.diskText, to: buffer.text)
        let change = TextOT.diff(from: buffer.diskText, to: disk)
        // Diffs are ordered ops over one text, so neither the transform nor the apply can fail; if one ever did, the disk
        // wins whole (never leave `diskText` ahead of a text that didn't take the change: autosave would undo it).
        let whole = [TextOp(offset: 0, length: buffer.text.utf16.count, text: disk)]
        let ops = (try? TextOT.transform(change, by: .disk, unsaved, by: Self.unsavedAuthor).0) ?? whole
        guard !ops.isEmpty else { return }
        let (applied, next) = (try? TextOT.apply(ops, to: buffer.text)).map { (ops, $0) } ?? (whole, disk)
        // Can't throw: `applied` was just applied to this text.
        try? commit(buffer, ops: applied, author: .disk, next: next)
    }

    private func buffer(_ key: Key, _ generation: UInt64) -> Buffer? {
        guard let buffer = buffers[key], buffer.generation == generation else { return nil }
        return buffer
    }

    // MARK: Test hooks

    func text(of bufferID: String) -> String? { keysByID[bufferID].flatMap { buffers[$0]?.text } }
    var bufferCount: Int { buffers.count }
    var isSaving: Bool { saving > 0 }
    var isAutosavePending: Bool { buffers.values.contains { $0.autosave != nil } }
    /// Steps queued or running on the buffers' I/O chains.
    var queuedIO: Int { ioSteps }
    /// Disk reads finished (catch-up, follower, merge before a write).
    var diskReads: Int { diskReadCount }
}
