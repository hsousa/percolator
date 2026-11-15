import Foundation

/// A transcript's rows in fixed-size chunks (#628), so `IncrementalTranscript` can change a few rows of a long
/// transcript it has already handed out without copying all of them: a write copies one chunk and the chunk list.
/// `generation` and `changes` (set by the builder only) tell the table what changed since the rows it applied before.
public struct TranscriptRows: RandomAccessCollection, MutableCollection, ExpressibleByArrayLiteral, Sendable {
    static let chunkShift = 6
    static let chunkSize = 1 << chunkShift

    private var chunks: [[TranscriptRow]] = []
    public private(set) var count = 0
    /// Nonzero only for rows from `IncrementalTranscript`: unique to that output (no two builders share one).
    var generation = 0
    /// What differs from the output with generation `changes.previous`; nil = unknown (diff everything).
    var changes: TranscriptRowChanges?

    public init() {}

    public init(_ rows: some Sequence<TranscriptRow>) {
        append(contentsOf: rows)
    }

    public init(arrayLiteral rows: TranscriptRow...) {
        self.init(rows)
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { count }

    /// A write drops the change hint: rows edited after the builder made them no longer match what it says changed
    /// (the builder sets its hint after its own writes).
    public subscript(position: Int) -> TranscriptRow {
        get { chunks[position >> Self.chunkShift][position & (Self.chunkSize - 1)] }
        set {
            chunks[position >> Self.chunkShift][position & (Self.chunkSize - 1)] = newValue
            generation = 0
            changes = nil
        }
    }

    mutating func append(_ row: TranscriptRow) {
        if count & (Self.chunkSize - 1) == 0 {
            var chunk: [TranscriptRow] = []
            chunk.reserveCapacity(Self.chunkSize)
            chunk.append(row)
            chunks.append(chunk)
        } else {
            chunks[chunks.count - 1].append(row)
        }
        count += 1
    }

    mutating func append(contentsOf rows: some Sequence<TranscriptRow>) {
        for row in rows { append(row) }
    }

    /// Keeps the first `newCount` rows.
    mutating func truncate(to newCount: Int) {
        guard newCount < count else { return }
        let keptChunks = (newCount + Self.chunkSize - 1) >> Self.chunkShift
        chunks.removeLast(chunks.count - keptChunks)
        let inLast = newCount & (Self.chunkSize - 1)
        if inLast != 0 { chunks[keptChunks - 1].removeLast(chunks[keptChunks - 1].count - inLast) }
        count = newCount
    }
}

/// What an `IncrementalTranscript` output changed from its `previous` one: the first `stablePrefix` rows keep their ids
/// and places, and among them only those at `changed` may differ; everything from `stablePrefix` on may differ.
struct TranscriptRowChanges: Equatable, Sendable {
    var previous: Int
    var stablePrefix: Int
    var changed: IndexSet
}
