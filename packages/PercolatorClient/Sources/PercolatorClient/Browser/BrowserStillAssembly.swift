import Foundation
import PercolatorProtocol

/// Puts a still's pieces (#1521) together: in order from the first, all of one picture, at most `maxStillBytes`. Anything
/// else drops what was collected (the daemon sends a new still when the page settles again).
struct BrowserStillAssembly {
    private var first: LaneStillChunk?
    private var next: UInt16 = 0
    private var bytes = Data()

    /// The whole picture once its last piece is in.
    mutating func add(_ piece: LaneStillChunk) -> (content: UInt32, width: Int, height: Int, png: Data)? {
        if piece.index == 0 {
            reset()
            first = piece
        }
        guard let first, piece.index == next, piece.content == first.content, piece.count == first.count, piece.width == first.width,
              piece.height == first.height, bytes.count + piece.bytes.count <= SimulatorWire.maxStillBytes else {
            reset()
            return nil
        }
        bytes += piece.bytes
        next += 1
        guard next == piece.count else { return nil }
        defer { reset() }
        return (piece.content, Int(piece.width), Int(piece.height), bytes)
    }

    mutating func reset() { self = Self() }
}
