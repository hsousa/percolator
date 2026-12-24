import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `preview.open` (#475, ADR 0004): the preview tab of `session` showing `path` (as `files.read` takes it), the
    /// session's existing tab when that file is already open, in `region` (nil: the daemon's default, side). The session's
    /// topic is held around the request (a remote daemon refuses it otherwise). Plain request: the tab arrives with
    /// `session.upserted`; the answer is the tab with the daemon's stored path.
    public func openPreviewTab(session: SessionID, path: String, region: LayoutRegion?) async throws -> PreviewTab {
        let request = Request.previewOpen(PreviewOpenParams(sessionID: session, path: path, region: region))
        switch try await send(request, holdingTopicOf: session) {
        case .previewTab(let tab): return tab
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// The whole of image or PDF `path` in `session` (#477: transcript thumbnails, the image viewer): one `files.read`, or
    /// `files.readRange` chunks past its single-answer cap, under the session's topic (a remote daemon refuses it
    /// otherwise). Text and other files throw `notAnImage`; a file over `FileChunk.maxFileBytes` throws `fileTooLarge`.
    public func readImageBytes(session: SessionID, path: String) async throws -> Data {
        await followSession(session)
        let content: FilePreviewSession.Content
        do {
            let key = FilePreviewKey(session: session, path: path)
            content = try await FilePreviewSession.content(key, from: StoreFileReads(store: self), chunkLength: FileChunk.maxLength)
            await unfollowSession(session)
        } catch {
            await unfollowSession(session)
            throw error
        }
        switch content {
        case .bytes(let data, _, _): return data
        case .tooLarge: throw ProtocolError(code: .fileTooLarge, message: "The file is too large to preview.")
        case .text, .media, .binary: throw Self.notAnImage
        }
    }

    /// `readImageBytes`'s refusal for a file that isn't an image or PDF.
    public static let notAnImage = ProtocolError(code: .invalidRequest, message: "The file isn't an image.")
}

/// `files.read`/`files.readRange` through the store's link, for `FilePreviewSession.content` (no following).
private struct StoreFileReads: FileReadSource {
    let store: DaemonStore

    func readFile(session: SessionID, path: String) async throws -> FileContent {
        switch try await store.send(.filesRead(FilePathParams(sessionID: session, path: path))) {
        case .fileContent(let content): return content
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    func readFileRange(session: SessionID, path: String, offset: Int, length: Int) async throws -> FileChunk {
        let params = FileRangeParams(sessionID: session, path: path, offset: offset, length: length)
        switch try await store.send(.filesReadRange(params)) {
        case .fileChunk(let chunk): return chunk
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }
}
