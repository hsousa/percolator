import Foundation
import PercolatorProtocol
import Synchronization

extension DaemonServer {
    /// A connection's editor holds (#1168, ADR 0038): one per (session, buffer), each with the task pushing its
    /// `editor.ops`/`editor.state`. At most `EditorLimits.maxPerConnection`. Once the connection ends (`cancelAll`), nothing
    /// is held again: a hold arriving later is let go.
    final class EditorHolds: Sendable {
        struct Key: Hashable {
            let session: SessionID
            let bufferID: String
        }

        private struct State {
            var holds: [Key: (holder: UInt64, task: Task<Void, Never>)] = [:]
            /// Bumped by each `remove(session:)` (`unsub`): an open that started before it holds nothing.
            var generations: [SessionID: Int] = [:]
            var ended = false
        }

        private let state = Mutex(State())

        func holder(_ key: Key) -> UInt64? { state.withLock { $0.holds[key]?.holder } }

        /// Taken on the read loop when an open starts; `insert` refuses once an `unsub` of the session came after it.
        func generation(of session: SessionID) -> Int { state.withLock { $0.generations[session] ?? 0 } }

        /// Holds `key` with `task`: the hold it replaced (to let go of), or `.refused` when over the limit or ended.
        enum Insert {
            case inserted(replaced: UInt64?)
            case refused(ProtocolError)
        }

        func insert(_ key: Key, holder: UInt64, task: Task<Void, Never>, generation: Int) -> Insert {
            let (outcome, replaced) = state.withLock { state -> (Insert, Task<Void, Never>?) in
                guard !state.ended else { return (.refused(ProtocolError(code: .internalError, message: "Connection closed")), nil) }
                guard state.generations[key.session] ?? 0 == generation else { return (.refused(DaemonServer.notSubscribed(key.session)), nil) }
                let previous = state.holds[key]
                guard previous != nil || state.holds.count < EditorLimits.maxPerConnection else {
                    return (.refused(ProtocolError(code: .invalidRequest, message: "Too many files open for editing at once")), nil)
                }
                state.holds[key] = (holder, task)
                return (.inserted(replaced: previous?.holder), previous?.task)
            }
            replaced?.cancel()
            return outcome
        }

        /// Removes `key`'s hold if it is still `holder`'s (a replaced hold's task ending removes nothing).
        func remove(_ key: Key, holder: UInt64? = nil) -> UInt64? {
            let removed = state.withLock { state -> (holder: UInt64, task: Task<Void, Never>)? in
                guard let entry = state.holds[key], holder == nil || entry.holder == holder else { return nil }
                state.holds[key] = nil
                return entry
            }
            removed?.task.cancel()
            return removed?.holder
        }

        /// `unsub session:<id>`: that session's holds, removed and their pushes stopped.
        func remove(session: SessionID) -> [(Key, UInt64)] {
            let removed = state.withLock { state -> [(Key, UInt64, Task<Void, Never>)] in
                state.generations[session, default: 0] += 1
                let matching = state.holds.filter { $0.key.session == session }
                for key in matching.keys { state.holds[key] = nil }
                return matching.map { ($0.key, $0.value.holder, $0.value.task) }
            }
            for entry in removed { entry.2.cancel() }
            return removed.map { ($0.0, $0.1) }
        }

        func cancelAll() {
            let tasks = state.withLock { state -> [Task<Void, Never>] in
                state.ended = true
                defer { state.holds = [:] }
                return state.holds.values.map(\.task)
            }
            // Each push task's stream ends with it, which lets go of its hold in the service.
            for task in tasks { task.cancel() }
        }
    }

    /// One `editor.open`, off the read loop: opens, answers, then pushes the buffer's ops and states until the hold ends.
    /// The answer goes out before any push.
    static func openEditor(
        _ params: EditorOpenParams, requestID: UInt64, files: any FilesServing, holds: EditorHolds, generation: Int, on connection: any FrameTransport
    ) async {
        let hold: EditorHold
        do {
            hold = try await files.editorOpen(params)
        } catch {
            let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error))
            do { try await send(.failure(failure), id: requestID, on: connection) } catch { connection.cancel() }
            return
        }
        guard let holder = hold.holder, let pushes = hold.pushes, let buffer = hold.opened.buffer else {
            do { try await send(.editorOpened(hold.opened), id: requestID, on: connection) } catch { connection.cancel() }
            return
        }
        let target = EditorBufferTarget(sessionID: params.sessionID, bufferID: buffer.bufferID)
        let key = EditorHolds.Key(session: params.sessionID, bufferID: buffer.bufferID)
        let answered = Latch()
        let task = Task {
            await answered.wait()
            await pushEditor(pushes, target: target, epoch: buffer.epoch, on: connection)
            // Ended by the service (session ended, daemon stopping, fell behind): the slot is free again.
            _ = holds.remove(key, holder: holder)
        }
        switch holds.insert(key, holder: holder, task: task, generation: generation) {
        case .refused(let refusal):
            task.cancel()
            answered.open()
            await files.editorClose(target, holder: holder)
            do { try await send(.failure(refusal), id: requestID, on: connection) } catch { connection.cancel() }
        case .inserted(let replaced):
            if let replaced { await files.editorClose(target, holder: replaced) }
            do {
                try await send(.editorOpened(hold.opened), id: requestID, on: connection)
            } catch {
                connection.cancel()
            }
            answered.open()
        }
    }

    /// One `editor.saveCopy` (#1175), off the read loop: writes the copy, then answers `.accepted` or the refusal.
    static func saveEditorCopy(
        _ params: EditorSaveCopyParams, holder: UInt64, requestID: UInt64, files: any FilesServing, on connection: any FrameTransport
    ) async {
        let response: Response
        do {
            try await files.editorSaveCopy(params, holder: holder)
            response = .accepted
        } catch {
            response = .failure(error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error)))
        }
        do { try await send(response, id: requestID, on: connection) } catch { connection.cancel() }
    }

    /// Sends every push; a stream the service ended without a closing state (this holder fell too far behind) gets one, so
    /// the client reopens. Cancelled (closed, replaced, connection gone): stops quietly.
    static func pushEditor(
        _ pushes: AsyncStream<EditorPush>, target: EditorBufferTarget, epoch: String, on connection: any FrameTransport
    ) async {
        var closed = false
        do {
            for await push in pushes {
                // A cancelled consumer still drains the stream's buffer: nothing queued goes out after a close (#1226).
                guard !Task.isCancelled else { return }
                switch push {
                case .ops(let ops):
                    try await connection.send(Envelope.editorOps(ops).frame())
                case .state(let state):
                    closed = closed || state.closed == true
                    try await connection.send(Envelope.editorState(state).frame())
                case .saved(let saved):
                    try await connection.send(Envelope.editorSaved(saved).frame())
                }
            }
            guard !Task.isCancelled, !closed else { return }
            let state = EditorState(sessionID: target.sessionID, bufferID: target.bufferID, epoch: epoch, editable: false, closed: true)
            try await connection.send(Envelope.editorState(state).frame())
        } catch {
            if !Task.isCancelled { connection.cancel() }
        }
    }

    /// `editor.close`: takes the hold off the connection at once (on the read loop, so a later open of the buffer is never
    /// undone), then answers once the service let go of it (the last holder's flush landed). A hold already gone (its
    /// stream ended) still waits for that buffer's flush (holder 0 is never issued). Unknown buffers are accepted.
    static func closeEditor(
        _ target: EditorBufferTarget, requestID: UInt64, files: (any FilesServing)?, holds: EditorHolds, on connection: any FrameTransport
    ) -> Task<Void, Never> {
        let holder = holds.remove(EditorHolds.Key(session: target.sessionID, bufferID: target.bufferID))
        return Task {
            await files?.editorClose(target, holder: holder ?? 0)
            _ = try? await send(.accepted, id: requestID, on: connection)
        }
    }

    /// `unsub session:<id>`: lets go of that session's holds; done once each is.
    static func releaseEditors(of session: SessionID, holds: EditorHolds, files: (any FilesServing)?) -> Task<Void, Never>? {
        let removed = holds.remove(session: session)
        guard let files, !removed.isEmpty else { return nil }
        return Task {
            for (key, holder) in removed {
                await files.editorClose(EditorBufferTarget(sessionID: key.session, bufferID: key.bufferID), holder: holder)
            }
        }
    }
}
