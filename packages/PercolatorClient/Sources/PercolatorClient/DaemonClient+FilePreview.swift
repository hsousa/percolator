import Foundation
import PercolatorProtocol

/// Reading a file whole (`FilePreviewSession.content`): one `files.read`, then `files.readRange` chunks.
public protocol FileReadSource: Sendable {
    func readFile(session: SessionID, path: String) async throws -> FileContent
    func readFileRange(session: SessionID, path: String, offset: Int, length: Int) async throws -> FileChunk
}

/// What `FilePreviewSession` needs from a daemon connection (#476, ADR 0004). `DaemonClient` is the real one; tests
/// script their own.
public protocol FilePreviewSource: FileReadSource {
    /// `path`'s changes in `session` (`files.watch`). Ends on `unwatch(file:in:)`, a newer `follow` of the same file, or
    /// when the connection closes. A remote daemon answers only for a session the connection joined.
    func follow(file path: String, in session: SessionID) async throws -> AsyncStream<FileChange>
    func unwatch(file path: String, in session: SessionID) async throws
}

/// A followed file of a connection: the path as sent (the daemon echoes it).
struct FileWatchKey: Hashable, Sendable {
    let session: SessionID
    let path: String
}

extension DaemonClient: FilePreviewSource {
    /// Changes a file stream keeps unread: each one only says "read again", so the newest few are plenty.
    static let fileWatchBuffer = 4

    public func follow(file path: String, in session: SessionID) async throws -> AsyncStream<FileChange> {
        if isClosed { throw ClientError.connectionClosed }
        let key = FileWatchKey(session: session, path: path)
        let (stream, continuation) = AsyncStream.makeStream(
            of: FileChange.self, bufferingPolicy: .bufferingNewest(Self.fileWatchBuffer)
        )
        // Registered before the request, so a push right behind the answer isn't missed.
        fileWatchStreams.updateValue(continuation, forKey: key)?.finish()
        do {
            try await expectAccepted(.filesWatch(FilePathParams(sessionID: session, path: path)))
        } catch {
            continuation.finish()
            if fileWatchStreams[key] == continuation { fileWatchStreams[key] = nil }
            throw error
        }
        return stream
    }

    public func unwatch(file path: String, in session: SessionID) async throws {
        fileWatchStreams.removeValue(forKey: FileWatchKey(session: session, path: path))?.finish()
        try await expectAccepted(.filesUnwatch(FilePathParams(sessionID: session, path: path)))
    }

    public func readFileRange(session: SessionID, path: String, offset: Int, length: Int) async throws -> FileChunk {
        switch try await request(.filesReadRange(FileRangeParams(sessionID: session, path: path, offset: offset, length: length))) {
        case .fileChunk(let chunk): return chunk
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// A push for a file nobody follows on this connection is dropped.
    func deliverFile(_ change: FileChanged) {
        fileWatchStreams[FileWatchKey(session: change.sessionID, path: change.path)]?.yield(change.change)
    }

    /// Connection teardown: every file stream ends, so each `FilePreviewSession` follows again on the next connection.
    func finishFileWatchStreams() {
        let streams = fileWatchStreams.values
        fileWatchStreams.removeAll()
        for continuation in streams { continuation.finish() }
    }
}
