import Foundation
import PercolatorProtocol
import Synchronization

/// One version of an audio or video file on a host (#1572).
public struct MediaFile: Hashable, Sendable {
    /// The daemon's MIME type.
    public let type: String
    public let size: Int64
    /// `FileChunk.version`: another one is another file.
    public let version: String

    public init(type: String, size: Int64, version: String) {
        self.type = type
        self.size = size
        self.version = version
    }
}

/// Reads parts of a `MediaFile` through `files.readRange` (#1572), a small piece at a time, so a seek that cancels a read
/// leaves at most one piece on the link. Made by `FilePreviewSession.mediaReader(for:)`.
public struct MediaFileReader: Sendable {
    /// The file is no longer the version asked for (its follow brings the new one).
    public struct Changed: Error, Equatable {
        public init() {}
    }

    /// Bytes per request: small enough to give way to a seek on a slow link, big enough for video on a fast one.
    public static let pieceLength = 512 << 10
    /// Transient refusals of one piece (the daemon's read deadline) before giving up.
    static let maxRefusals = 3

    public let file: MediaFile
    private let key: FilePreviewKey
    private let backoff: Backoff
    private let clock: any Clock<Duration>
    private let pieceLength: Int
    private let link: MediaReadLink

    init(
        key: FilePreviewKey, file: MediaFile, backoff: Backoff, clock: any Clock<Duration>, pieceLength: Int = Self.pieceLength,
        link: MediaReadLink
    ) {
        self.key = key
        self.file = file
        self.backoff = backoff
        self.clock = clock
        self.pieceLength = pieceLength
        self.link = link
    }

    /// Hands `range` (cut to the file) to `deliver` in order, piece by piece. Throws `Changed` when the file isn't `file` any
    /// more, the daemon's refusal, or `CancellationError`. `deliver` runs on the caller's actor.
    public nonisolated(nonsending) func read(_ range: Range<Int64>, deliver: (Data) async -> Void) async throws {
        var offset = max(0, range.lowerBound)
        let end = min(range.upperBound, file.size)
        while offset < end {
            let data = try await piece(at: offset, length: Int(min(Int64(pieceLength), end - offset)))
            try Task.checkCancellation()
            await deliver(data)
            offset += Int64(data.count)
        }
    }

    /// One piece; a lost connection (or a topic its new link hasn't joined yet) is waited out.
    private func piece(at offset: Int64, length: Int) async throws -> Data {
        var attempt = 0
        var refusals = 0
        while true {
            try Task.checkCancellation()
            do {
                if let source = try await link.source() {
                    let chunk = try await source.readFileRange(session: key.session, path: key.path, offset: Int(offset), length: length)
                    guard chunk.version == file.version, chunk.total == file.size, (1 ... length).contains(chunk.data.count) else {
                        throw Changed()
                    }
                    return chunk.data
                }
            } catch let error as ProtocolError where error.code == .notSubscribed {
                // The preview's follow joins the topic again.
            } catch let error as ProtocolError where error.code == .internalError {
                refusals += 1
                if refusals >= Self.maxRefusals { throw error }
            } catch {
                guard Self.lostConnection(error) else { throw error }
            }
            link.lost()
            attempt += 1
            try await clock.sleep(for: backoff.delay(forAttempt: attempt))
        }
    }
    /// A pending request ends with whatever ended its transport (`WebSocketTransportError`, a network error), not only with
    /// `connectionClosed`.
    private static func lostConnection(_ error: any Error) -> Bool {
        if let error = error as? ClientError { return error == .connectionClosed }
        return !(error is ProtocolError || error is Changed || error is CancellationError)
    }
}

/// The connection a preview's media reads go through. Kept between reads: only a new one is asked on the main actor, so a
/// main thread that waits for a player's bytes doesn't hold them up.
final class MediaReadLink: Sendable {
    private struct State {
        var source: (any FileReadSource)?
        var ended = false
    }

    private let state = Mutex(State())
    private let provider: @MainActor @Sendable () -> (any FileReadSource)?

    init(provider: @escaping @MainActor @Sendable () -> (any FileReadSource)?) { self.provider = provider }

    /// The current connection (nil: none now); throws `CancellationError` once ended.
    func source() async throws -> (any FileReadSource)? {
        if let source = try kept() { return source }
        await refresh()
        return try kept()
    }

    @MainActor func refresh() {
        let source = provider()
        state.withLock { $0.source = source }
    }

    /// The kept connection failed: the next read asks for the current one.
    func lost() { state.withLock { $0.source = nil } }

    func end() {
        state.withLock {
            $0.ended = true
            $0.source = nil
        }
    }

    private func kept() throws -> (any FileReadSource)? {
        try state.withLock {
            if $0.ended { throw CancellationError() }
            return $0.source
        }
    }
}
