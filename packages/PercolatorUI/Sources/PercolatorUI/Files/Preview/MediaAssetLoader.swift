import AVFoundation
import Foundation
import PercolatorClient
import Synchronization
import UniformTypeIdentifiers

/// Feeds a player one `MediaFile` from its host (#1572): answers AVFoundation's byte-range requests with `MediaFileReader`
/// pieces, so nothing is downloaded whole or written to disk. A cancelled request (a seek) stops its read. State lives on
/// `queue`, where AVFoundation calls the delegate: never the main queue, which may wait on an asset.
final class MediaAssetLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    /// A scheme AVFoundation can't load itself, so every request comes here.
    static let scheme = "percolator-media"

    private let reader: MediaFileReader
    private let contentType: String
    private let queue = DispatchQueue(label: "dev.percolator.media-loader")
    /// A read that failed for good (never a cancelled one). AVFoundation tells nobody: a ready item just stalls.
    private let onFailure: @MainActor @Sendable () -> Void
    private let changed = Mutex(false)
    /// On `queue`: the running read of each request.
    private var reads: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// On `queue`: set by `stop`; later requests are refused.
    private var stopped = false

    init(reader: MediaFileReader, name: String, onFailure: @escaping @MainActor @Sendable () -> Void) {
        self.reader = reader
        self.onFailure = onFailure
        let ext = FilePreviewPresentation.fileExtension(name)
        contentType = (UTType(filenameExtension: ext) ?? UTType(mimeType: reader.file.type) ?? .movie).identifier
    }

    /// A read met another version of the file; set before AVFoundation hears of the failure.
    var sawChange: Bool { changed.withLock { $0 } }

    /// An asset read through this loader; the caller keeps the loader (the asset holds it weakly).
    func asset() -> AVURLAsset {
        // A fixed URL: a path would only leak into AVFoundation's logs.
        guard let url = URL(string: Self.scheme + "://file") else { preconditionFailure("a constant URL") }
        let asset = AVURLAsset(url: url)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    /// Ends every read; requests still open fail.
    func stop() {
        queue.async { [self] in
            stopped = true
            for read in reads.values { read.cancel() }
        }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard !stopped else { return false }
        let file = reader.file
        if let info = loadingRequest.contentInformationRequest {
            // A type outside the allowed ones makes `finishLoading` throw: refused here, the asset fails to load.
            if let allowed = info.allowedContentTypes, !allowed.isEmpty, !allowed.contains(contentType) { return false }
            info.contentType = contentType
            info.contentLength = file.size
            info.isByteRangeAccessSupported = true
        }
        guard let data = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return true
        }
        let start = data.requestedOffset
        let end = data.requestsAllDataToEndOfResource ? file.size : min(file.size, start + Int64(data.requestedLength))
        let request = Request(loadingRequest)
        // The read keeps the loader until it ends; `stop` ends it.
        reads[request.id] = Task { [self] in
            let failure: (any Error)?
            do {
                try await reader.read(min(start, end) ..< end) { piece in
                    // Waited for, so a request holds at most one piece not handed over yet.
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        queue.async {
                            request.respond(piece)
                            done.resume()
                        }
                    }
                }
                failure = nil
            } catch {
                failure = error
            }
            if failure is MediaFileReader.Changed { changed.withLock { $0 = true } }
            queue.async { [self] in
                reads[request.id] = nil
                request.finish(failure)
            }
            // After `finish`: the main thread may be waiting for it.
            if let failure, !(failure is CancellationError), !Task.isCancelled { await onFailure() }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        reads.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }

    /// A loading request, touched only on the loader's queue.
    private struct Request: @unchecked Sendable {
        private let request: AVAssetResourceLoadingRequest

        init(_ request: AVAssetResourceLoadingRequest) { self.request = request }

        var id: ObjectIdentifier { ObjectIdentifier(request) }

        func respond(_ data: Data) {
            guard !request.isCancelled, !request.isFinished else { return }
            request.dataRequest?.respond(with: data)
        }

        func finish(_ error: (any Error)?) {
            guard !request.isCancelled, !request.isFinished else { return }
            if let error { request.finishLoading(with: error) } else { request.finishLoading() }
        }
    }
}
