import Foundation
import PercolatorProtocol

/// A held buffer's push (`editor.ops` / `editor.state` / `editor.saved`, ADR 0038).
public enum EditorEvent: Sendable, Equatable {
    case ops(EditorOps)
    case state(EditorState)
    case saved(EditorSaved)
}

/// `editor.open`'s answer, with the buffer's pushes when the daemon holds one for this connection (`opened.buffer`).
public struct EditorOpening: Sendable {
    public let opened: EditorOpened
    /// nil when `opened.buffer` is nil (a read-only preview). Ends on `closeEditor`, a newer open of the same buffer on
    /// this connection, a `closed` state (delivered first), the connection closing, or a consumer `maxBufferedEvents`
    /// behind: each means "reopen to keep editing".
    public let events: AsyncStream<EditorEvent>?

    public init(opened: EditorOpened, events: AsyncStream<EditorEvent>?) {
        self.opened = opened
        self.events = events
    }
}

/// What `EditorSession` needs from a daemon connection (#1169). `DaemonClient` is the real one; tests script their own.
public protocol EditorSource: Sendable {
    /// `editor.open`. A remote daemon answers only for a session the connection joined.
    func openEditor(session: SessionID, path: String, unlock: Bool) async throws -> EditorOpening
    /// `editor.edit`: the revision the edit became. Its own `editor.ops` push may come before or after.
    func editEditor(_ params: EditorEditParams) async throws -> Int
    /// `editor.close`: ends the buffer's pushes at once, returns once the daemon let go of it (its last autosave landed).
    func closeEditor(session: SessionID, bufferID: String) async throws
    /// `editor.saveCopy` (#1175): the held buffer's text as a new workspace file; `fileExists` unless `replace`.
    func saveEditorCopy(_ params: EditorSaveCopyParams) async throws
    /// `editor.select` (#1174): this connection's caret/selection in a buffer it holds.
    func selectEditor(_ params: EditorSelectParams) async throws
}

extension EditorSource {
    public func saveEditorCopy(_ params: EditorSaveCopyParams) async throws {
        throw ProtocolError(code: .unsupported, message: "Saving a copy isn't available")
    }

    /// A source that keeps no selections drops the report (it is best-effort: the next move sends another).
    public func selectEditor(_ params: EditorSelectParams) async throws {}
}

/// An `editor.open` awaiting its answer.
struct PendingEditorOpen: Sendable {
    let session: SessionID
    let continuation: AsyncStream<EditorEvent>.Continuation
}

/// A held buffer of a connection.
struct EditorStreamKey: Hashable, Sendable {
    let session: SessionID
    let bufferID: String
}

extension DaemonClient: EditorSource {
    /// Pushes a buffer's stream keeps unread before it ends (the consumer reopens and rebases). Above the daemon's own
    /// per-holder queue, so a healthy consumer never hits it.
    static let maxBufferedEditorEvents = 4096

    public func openEditor(session: SessionID, path: String, unlock: Bool) async throws -> EditorOpening {
        if isClosed { throw ClientError.connectionClosed }
        // Never sent: nothing to wait for an answer of.
        try Task.checkCancellation()
        let (stream, continuation) = AsyncStream.makeStream(
            of: EditorEvent.self, bufferingPolicy: .bufferingOldest(Self.maxBufferedEditorEvents)
        )
        // Registered by the answer itself (`acceptEditorOpen`), before any push behind it is handled. `request` takes
        // `nextID` before it first suspends.
        let requestID = nextID
        pendingEditorOpens[requestID] = PendingEditorOpen(session: session, continuation: continuation)
        let response: Response
        do {
            response = try await request(.editorOpen(EditorOpenParams(sessionID: session, path: path, unlock: unlock)))
        } catch is CancellationError {
            // Kept: an answer still on its way lets go of the hold it got (`acceptEditorOpen`).
            continuation.finish()
            throw CancellationError()
        } catch {
            pendingEditorOpens.removeValue(forKey: requestID)?.continuation.finish()
            throw error
        }
        // Answered with no buffer, or failed: nothing registered it.
        pendingEditorOpens.removeValue(forKey: requestID)?.continuation.finish()
        switch response {
        case .editorOpened(let opened): return EditorOpening(opened: opened, events: opened.buffer == nil ? nil : stream)
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    public func editEditor(_ params: EditorEditParams) async throws -> Int {
        switch try await request(.editorEdit(params)) {
        case .editorEdited(let edited): return edited.revision
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    public func selectEditor(_ params: EditorSelectParams) async throws {
        try await expectAccepted(.editorSelect(params))
    }

    public func closeEditor(session: SessionID, bufferID: String) async throws {
        editorStreams.removeValue(forKey: EditorStreamKey(session: session, bufferID: bufferID))?.finish()
        try await expectAccepted(.editorClose(EditorBufferTarget(sessionID: session, bufferID: bufferID)))
    }

    public func saveEditorCopy(_ params: EditorSaveCopyParams) async throws {
        try await expectAccepted(.editorSaveCopy(params))
    }

    /// `editor.open`'s answer (any, before `receive`'s pending check: a cancelled open's too), handled as it arrives: the buffer's stream replaces any older one of this connection (the
    /// daemon replaced that hold). An answer nobody waits for any more (`abandoned`: the open was cancelled) lets go of
    /// the hold it got.
    func acceptEditorOpen(_ requestID: UInt64, _ response: Response, abandoned: Bool) {
        guard let pendingOpen = pendingEditorOpens.removeValue(forKey: requestID) else { return }
        guard case .editorOpened(let opened) = response, let buffer = opened.buffer else {
            pendingOpen.continuation.finish()
            return
        }
        let key = EditorStreamKey(session: pendingOpen.session, bufferID: buffer.bufferID)
        guard !abandoned else {
            pendingOpen.continuation.finish()
            // A newer open of the session (answered, or still on its way: maybe the same file) replaces this hold on the
            // daemon; a close now would end that one. Left held, it goes with the topic or the connection.
            let superseded = editorStreams[key] != nil || pendingEditorOpens.values.contains { $0.session == key.session }
            if !superseded { Task { try? await self.closeEditor(session: key.session, bufferID: key.bufferID) } }
            return
        }
        editorStreams.updateValue(pendingOpen.continuation, forKey: key)?.finish()
    }

    /// A push for a buffer this connection holds no stream for is dropped. A `closed` state ends the stream after it.
    func deliverEditor(_ event: EditorEvent) {
        let key: EditorStreamKey
        let closes: Bool
        switch event {
        case .ops(let ops):
            key = EditorStreamKey(session: ops.sessionID, bufferID: ops.bufferID)
            closes = false
        case .state(let state):
            key = EditorStreamKey(session: state.sessionID, bufferID: state.bufferID)
            closes = state.closed == true
        case .saved(let saved):
            key = EditorStreamKey(session: saved.sessionID, bufferID: saved.bufferID)
            closes = false
        }
        guard let continuation = editorStreams[key] else { return }
        if case .dropped = continuation.yield(event) {
            // The consumer fell behind: end the stream so it reopens and rebases.
            editorStreams[key] = nil
            continuation.finish()
            return
        }
        if closes {
            editorStreams[key] = nil
            continuation.finish()
        }
    }

    /// Connection teardown: every buffer stream ends, so each `EditorSession` reopens on the next connection.
    func finishEditorStreams() {
        let streams = Array(editorStreams.values) + pendingEditorOpens.values.map(\.continuation)
        editorStreams.removeAll()
        pendingEditorOpens.removeAll()
        for continuation in streams { continuation.finish() }
    }
}
