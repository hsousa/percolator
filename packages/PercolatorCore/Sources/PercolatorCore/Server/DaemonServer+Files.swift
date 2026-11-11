import Foundation
import PercolatorProtocol

extension DaemonServer {
    /// One `files.subscribe`, the `followDiff` way: waits for the stream (or unsubscribe) it replaces, subscribes, answers
    /// `.accepted`, then pushes every `FilesChanged` until cancelled or the service ends the stream. Cancelled before it
    /// answers, it lets go of any subscription and answers with a failure. Only a failed send drops the connection.
    static func followFiles(
        _ session: SessionID, requestID: UInt64, replacing previous: Task<Void, Never>?, files: any FilesServing,
        on connection: any FrameTransport
    ) async {
        // The replaced stream must be fully done before the answer goes out, or one of its pushes could land after it.
        await previous?.value
        let superseded = ProtocolError(code: .internalError, message: "This files subscription was replaced or unsubscribed")
        guard !Task.isCancelled else {
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        let events: AsyncStream<FilesChanged>
        do {
            events = try await files.subscribe(session)
        } catch {
            let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error))
            do { try await send(.failure(failure), id: requestID, on: connection) } catch { connection.cancel() }
            return
        }
        guard !Task.isCancelled else {
            // Iterating in a cancelled task ends the stream at once, which drops this subscriber from the service.
            for await _ in events {}
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        do {
            guard try await send(.accepted, id: requestID, on: connection) else { return }
            for await change in events {
                try await connection.send(Envelope.filesChanged(change).frame())
            }
        } catch {
            // Cancellation (replaced, unsubscribed, teardown) is not a transport failure.
            if !Task.isCancelled { connection.cancel() }
        }
    }

    /// A connection's `files.watch` streams (#474), one per (session, path as sent). A second watch of one key replaces
    /// the first; `files.unwatch` answers once its stream is done. At most `FileWatchLimits.maxPerConnection` live at once.
    struct FileWatchStreams {
        private struct Key: Hashable {
            let session: SessionID
            let path: String
        }

        /// A one-way flag set from the watch's task (the same shape a terminal stream's close uses).
        typealias Ended = TerminalStreamClosed

        /// A watch's task; `ended` is set once its `followFile` returns (refused, or its stream ended), `nil` for an
        /// unwatch's or unsub's stand-in. Only watches not yet ended count toward the limit.
        private var tasks: [Key: (task: Task<Void, Never>, ended: Ended?)] = [:]

        private var liveCount: Int { tasks.values.count { $0.ended.map { !$0.isMarked } ?? false } }

        /// Starts (or replaces) the watch; the refusal to answer instead when the connection is at its limit.
        mutating func watch(
            _ params: FilePathParams, requestID: UInt64, files: any FilesServing, on connection: any FrameTransport
        ) -> ProtocolError? {
            let key = Key(session: params.sessionID, path: params.path)
            let previous = tasks[key]
            let replacesLive = previous?.ended.map { !$0.isMarked } ?? false
            if !replacesLive, liveCount >= FileWatchLimits.maxPerConnection {
                return ProtocolError(code: .invalidRequest, message: "Too many files followed at once")
            }
            previous?.task.cancel()
            let ended = Ended()
            tasks[key] = (Task {
                defer { ended.mark() }
                await DaemonServer.followFile(
                    params, requestID: requestID, replacing: previous?.task, files: files, on: connection, ended: ended
                )
            }, ended)
            return nil
        }

        mutating func unwatch(_ params: FilePathParams, requestID: UInt64, on connection: any FrameTransport) {
            let key = Key(session: params.sessionID, path: params.path)
            let previous = tasks[key]
            previous?.task.cancel()
            tasks[key] = (Task {
                await previous?.task.value
                _ = try? await DaemonServer.send(.accepted, id: requestID, on: connection)
            }, nil)
        }

        /// `unsub session:<id>`: stops that session's watches; the stand-ins end once they have.
        mutating func stop(session: SessionID) -> [Task<Void, Never>] {
            var stopping: [Task<Void, Never>] = []
            for (key, entry) in tasks where key.session == session {
                entry.task.cancel()
                let standIn = Task { await entry.task.value }
                tasks[key] = (standIn, nil)
                stopping.append(standIn)
            }
            return stopping
        }

        func cancelAll() {
            for entry in tasks.values { entry.task.cancel() }
        }
    }

    /// One `files.watch`, the `followFiles` way: waits for the stream it replaces, watches, answers `.accepted`, then pushes
    /// every change as a `file` envelope (the path as the client sent it) until cancelled or the service ends the stream.
    /// `ended` is marked before a failure answer goes out, so a client that read the refusal finds the slot free.
    static func followFile(
        _ params: FilePathParams, requestID: UInt64, replacing previous: Task<Void, Never>?, files: any FilesServing,
        on connection: any FrameTransport, ended: FileWatchStreams.Ended? = nil
    ) async {
        await previous?.value
        let superseded = ProtocolError(code: .internalError, message: "This file watch was replaced or ended")
        guard !Task.isCancelled else {
            ended?.mark()
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        let events: AsyncStream<FileChange>
        do {
            events = try await files.watch(params.sessionID, path: params.path)
        } catch {
            let failure = error as? ProtocolError ?? ProtocolError(code: .internalError, message: String(describing: error))
            ended?.mark()
            do { try await send(.failure(failure), id: requestID, on: connection) } catch { connection.cancel() }
            return
        }
        guard !Task.isCancelled else {
            for await _ in events {}
            ended?.mark()
            _ = try? await send(.failure(superseded), id: requestID, on: connection)
            return
        }
        do {
            guard try await send(.accepted, id: requestID, on: connection) else { return }
            for await change in events {
                try await connection.send(Envelope.fileChanged(FileChanged(sessionID: params.sessionID, path: params.path, change: change)).frame())
            }
        } catch {
            if !Task.isCancelled { connection.cancel() }
        }
    }
}
