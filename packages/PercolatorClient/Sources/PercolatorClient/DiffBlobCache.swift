import Foundation
import PercolatorProtocol

/// `diff.blob` answers a diff source keeps (#1153), by path, file hash and side, oldest dropped past `budget` bytes. A
/// size-only answer never stands in for the bytes; a full one answers a size-only ask.
struct DiffBlobCache {
    static let defaultBudget = 32 << 20

    private struct Key: Hashable {
        let path: String
        let hash: String
        let side: DiffBlobSide
        let sizeOnly: Bool
    }

    let budget: Int
    private var blobs: [Key: DiffBlob] = [:]
    private var order: [Key] = []
    private var bytes = 0

    init(budget: Int = Self.defaultBudget) {
        self.budget = budget
    }

    func answer(path: String, hash: String, side: DiffBlobSide, sizeOnly: Bool) -> DiffBlob? {
        if let full = blobs[Key(path: path, hash: hash, side: side, sizeOnly: false)] {
            return sizeOnly ? DiffBlob(sessionID: full.sessionID, path: full.path, side: full.side, size: full.size, data: nil) : full
        }
        return sizeOnly ? blobs[Key(path: path, hash: hash, side: side, sizeOnly: true)] : nil
    }

    mutating func remember(_ blob: DiffBlob, hash: String, sizeOnly: Bool) {
        let key = Key(path: blob.path, hash: hash, side: blob.side, sizeOnly: sizeOnly)
        let count = blob.data?.count ?? 0
        guard count <= budget, blobs[key] == nil else { return }
        blobs[key] = blob
        order.append(key)
        bytes += count
        while bytes > budget, !order.isEmpty { forget(order[0]) }
    }

    /// Drops answers for files whose hash is no longer `files`'.
    mutating func keep(_ files: [DiffFileSummary]) {
        let hashes = Dictionary(files.map { ($0.path, $0.hash) }, uniquingKeysWith: { first, _ in first })
        for key in order where hashes[key.path] != key.hash { forget(key) }
    }

    private mutating func forget(_ key: Key) {
        bytes -= blobs.removeValue(forKey: key)?.data?.count ?? 0
        order.removeAll { $0 == key }
    }
}
