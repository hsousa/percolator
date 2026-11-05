import CoreGraphics
import PercolatorClient

/// Local thumbnails for the composer field's image chips (#270): which items need decoding, and the decode itself.
enum ComposerChipThumbnails {
    /// A decoded thumbnail with the upload it came from: the same number in another draft (or after a re-add) is not reused.
    struct Entry {
        var token: UploadToken?
        var image: CGImage
    }

    /// What the thumbnails depend on: each image item's number, its upload and whether its local original is there.
    struct Key: Hashable {
        var number: Int
        var token: UploadToken?
        var hasSource: Bool
    }

    /// One item still to decode.
    struct Job {
        var number: Int
        var token: UploadToken?
        var source: UploadSource
    }

    static func key(items: [ComposerAttachments.Item], source: (UploadToken) -> UploadSource?) -> [Key] {
        items.filter { $0.kind == .image }.map { Key(number: $0.number, token: $0.token, hasSource: $0.token.flatMap(source) != nil) }
    }

    /// Image items with a local source: an `existing` entry for the same number and upload is kept, the rest are jobs.
    static func plan(
        items: [ComposerAttachments.Item], existing: [Int: Entry], source: (UploadToken) -> UploadSource?
    ) -> (reused: [Int: Entry], jobs: [Job]) {
        var reused: [Int: Entry] = [:]
        var jobs: [Job] = []
        for item in items where item.kind == .image {
            guard let token = item.token, let local = source(token) else { continue }
            if let entry = existing[item.number], entry.token == token {
                reused[item.number] = entry
            } else {
                jobs.append(Job(number: item.number, token: token, source: local))
            }
        }
        return (reused, jobs)
    }

    nonisolated static func decode(_ source: UploadSource, maxPixels: Int) -> CGImage? {
        switch source {
        case .file(let url): AttachmentThumbnail.decode(url, maxPixels: maxPixels)
        case .data(let bytes, _, _): FilePresentation.decodeImage(bytes, maxPixels: maxPixels)
        }
    }
}
