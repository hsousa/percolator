import Foundation
import PercolatorProtocol

/// What `FilesSession` needs from a daemon connection. `DaemonClient` is the real one; tests script their own.
public protocol FilesSource: Sendable {
    /// `session`'s workspace changes, one `FilesChanged` per daemon batch. Ends on `unsubscribe(files:)`, a newer
    /// `follow` of the same session, or when the connection closes. A remote daemon answers only for a session the
    /// connection joined (`sub session:<id>`, `DaemonStore.followSession`).
    func follow(files session: SessionID) async throws -> AsyncStream<FilesChanged>
    func unsubscribe(files session: SessionID) async throws
    func listFiles(session: SessionID, path: String) async throws -> FileListing
    func readFile(session: SessionID, path: String) async throws -> FileContent
    func searchFiles(session: SessionID, query: String) async throws -> FileSearchResult
}

extension DaemonClient: FilesSource {
    /// Batches a files stream keeps unread.
    static let filesBuffer = 16

    /// One `files.subscribe` stream. The buffer always holds a suffix of what was yielded (newest kept, oldest read or
    /// dropped first), so `sinceOverflow` (batches yielded after the newest `overflow`) says whether that overflow is
    /// still unread once the buffer is full.
    struct FilesSubscription {
        let continuation: AsyncStream<FilesChanged>.Continuation
        var sinceOverflow: Int?
    }

    /// The stream keeps the 16 newest batches; when one had to be dropped an `overflow` batch follows (re-list all),
    /// unless one is still unread.
    public func follow(files session: SessionID) async throws -> AsyncStream<FilesChanged> {
        if isClosed { throw ClientError.connectionClosed }
        let (stream, continuation) = AsyncStream.makeStream(
            of: FilesChanged.self, bufferingPolicy: .bufferingNewest(Self.filesBuffer)
        )
        // Registered before the request, so a push right behind the answer isn't missed.
        filesStreams.updateValue(FilesSubscription(continuation: continuation), forKey: session)?.continuation.finish()
        do {
            try await expectAccepted(.filesSubscribe(SessionTarget(sessionID: session)))
        } catch {
            continuation.finish()
            if filesStreams[session]?.continuation == continuation { filesStreams[session] = nil }
            throw error
        }
        return stream
    }

    public func unsubscribe(files session: SessionID) async throws {
        filesStreams.removeValue(forKey: session)?.continuation.finish()
        try await expectAccepted(.filesUnsubscribe(SessionTarget(sessionID: session)))
    }

    public func listFiles(session: SessionID, path: String) async throws -> FileListing {
        switch try await request(.filesList(FilePathParams(sessionID: session, path: path))) {
        case .fileListing(let listing): return listing
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    public func readFile(session: SessionID, path: String) async throws -> FileContent {
        switch try await request(.filesRead(FilePathParams(sessionID: session, path: path))) {
        case .fileContent(let content): return content
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    public func searchFiles(session: SessionID, query: String) async throws -> FileSearchResult {
        switch try await request(.filesSearch(FileSearchParams(sessionID: session, query: query))) {
        case .fileSearch(let result): return result
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// A batch the consumer had no room for is unknown change: an `overflow` follows so everything is re-listed. At most
    /// one overflow is unread at a time (a flood costs one full re-list, not one per drop).
    func deliverFiles(_ change: FilesChanged) {
        guard var subscription = filesStreams[change.sessionID] else { return }
        let result = subscription.continuation.yield(change)
        subscription.sinceOverflow = change.overflow == true ? 0 : subscription.sinceOverflow.map { $0 + 1 }
        if case .dropped = result, (subscription.sinceOverflow ?? Self.filesBuffer) >= Self.filesBuffer {
            subscription.continuation.yield(FilesChanged(sessionID: change.sessionID, dirs: [], overflow: true))
            subscription.sinceOverflow = 0
        }
        filesStreams[change.sessionID] = subscription
    }

    /// Connection teardown: every files stream ends, so each `FilesSession` resubscribes on the next connection.
    func finishFilesStreams() {
        let streams = filesStreams.values
        filesStreams.removeAll()
        for subscription in streams { subscription.continuation.finish() }
    }
}
