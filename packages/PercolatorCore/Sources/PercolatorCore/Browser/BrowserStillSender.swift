import Foundation
import PercolatorProtocol

/// Sends one lossless still (#1521) to one viewer in small pieces between video frames. Pure, like `BrowserMediaSender`:
/// time is `now`; the caller asks for `next` only while no video waits. A still is worth sending only while the page keeps
/// showing its content, so other content on a video record drops it; a link that would take over `giveUp` never gets it.
struct BrowserStillSender: Sendable {
    /// A piece takes at most this long at the video's bitrate, so it never holds a frame back for much longer.
    static let pieceTime = 0.05
    static let pieceBytes = 4 * 1024 ... 32 * 1024
    /// Unacked pieces: grows by one per ack faster than `fastAck`, back to the start on a slower one.
    static let window = 2 ... 8
    static let fastAck: Duration = .milliseconds(50)
    /// Judged by what was acked once pieces were on the way this long (time the video kept the still waiting is not the
    /// link's: the host never sends the same still again).
    static let judgeAfter: Duration = .milliseconds(500)
    static let giveUp: Duration = .seconds(3)
    /// A piece unacked for longer no longer counts as on the link.
    static let forgetAfter: Duration = .seconds(5)

    private struct Still: Sendable {
        let content: UInt32
        let width: UInt16
        let height: UInt16
        let payload: Data
        let pieceBytes: Int
        var next = 0
        var acked = 0
        /// Time with pieces on the way, up to `busySince`.
        var busy: Duration = .zero
        var busySince: Duration?
        var count: Int { (payload.count + pieceBytes - 1) / pieceBytes }

        func busyTime(now: Duration) -> Duration { busy + (busySince.map { now - $0 } ?? .zero) }
    }

    private struct Piece: Hashable, Sendable {
        let content: UInt32
        let index: UInt16
    }

    private var still: Still?
    private var window = Self.window.lowerBound
    /// Pieces sent and not acked, a dropped still's too: they take up the link either way.
    private var onLink: [Piece: Duration] = [:]

    var isSending: Bool { still != nil }

    /// Pieces are on the way: whatever is sent now arrives behind them.
    func isOnLink(now: Duration) -> Bool { onLink.values.contains { now - $0 < Self.forgetAfter } }

    /// The host's still: replaces an earlier one.
    mutating func offer(_ record: HostMediaRecord, bitrate: Int) {
        guard let content = record.content, !record.payload.isEmpty, record.payload.count <= SimulatorWire.maxStillBytes,
              record.width > 0, record.height > 0 else { return }
        let bytes = Int(Double(bitrate) / 8 * Self.pieceTime)
        still = Still(content: content, width: record.width, height: record.height, payload: record.payload,
                      pieceBytes: min(max(bytes, Self.pieceBytes.lowerBound), Self.pieceBytes.upperBound))
        window = Self.window.lowerBound
    }

    /// A video record of `content` came: a still of any other content shows an older page.
    mutating func videoCame(content: UInt32?) {
        if still?.content != content { still = nil }
    }

    mutating func cancel() { still = nil }

    /// The next piece to send, nil when none may go now.
    mutating func next(epoch: UInt32, now: Duration) -> LaneStillChunk? {
        dropIfSlow(now: now)
        onLink = onLink.filter { now - $0.value < Self.forgetAfter }
        guard var current = still, current.next < current.count, onLink.count < window else { return nil }
        let index = UInt16(current.next)
        let from = current.payload.startIndex + current.next * current.pieceBytes
        let bytes = current.payload[from ..< min(from + current.pieceBytes, current.payload.endIndex)]
        current.next += 1
        if current.busySince == nil { current.busySince = now }
        onLink[Piece(content: current.content, index: index)] = now
        still = current
        return LaneStillChunk(epoch: epoch, content: current.content, index: index, count: UInt16(current.count), width: current.width,
                              height: current.height, bytes: Data(bytes))
    }

    /// The viewer has a piece whole. A repeated or a never-sent one changes nothing.
    mutating func ack(content: UInt32, index: UInt16, now: Duration) {
        guard let sentAt = onLink.removeValue(forKey: Piece(content: content, index: index)), var current = still, current.content == content
        else { return }
        current.acked += 1
        if current.acked == current.next {
            current.busy = current.busyTime(now: now)
            current.busySince = nil
        }
        window = now - sentAt < Self.fastAck ? min(window + 1, Self.window.upperBound) : Self.window.lowerBound
        still = current.acked == current.count ? nil : current
    }

    /// Also called on the caller's tick: a viewer that acks nothing never asks for the next piece.
    mutating func dropIfSlow(now: Duration) {
        guard let current = still else { return }
        let busy = current.busyTime(now: now)
        guard busy >= Self.judgeAfter else { return }
        if current.acked == 0 || busy * current.count > Self.giveUp * current.acked { still = nil }
    }
}
