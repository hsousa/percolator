/// The transient padding below a pinned transcript's last row after a collapse (#913): the rows above keep their place
/// (the row under the cursor stays), so the shorter document would clamp the view; the padding holds the view where it
/// is. It only shrinks: scrolling up or content landing below makes part of it unneeded, and what is gone never comes
/// back until the next collapse. Pure: offsets on the scroll axis (0 = top).
struct TranscriptBottomPadding: Equatable {
    /// Closer than this: gone.
    static let epsilon = 0.5

    private(set) var height = 0.0

    var isActive: Bool { height > 0 }

    /// A collapse left the view at `offset` with the real content ending at `realMax` (the largest offset without
    /// padding): pads the shortfall. Never shrinks an existing padding (a second collapse keeps what it needs).
    mutating func grant(offset: Double, realMax: Double) {
        let needed = offset - realMax
        guard needed.isFinite, needed > height + Self.epsilon else { return }
        height = needed
    }

    /// The view is at `offset` with the real content ending at `realMax`: keeps only what that position still needs.
    /// True when the height changed.
    @discardableResult
    mutating func observe(offset: Double, realMax: Double) -> Bool {
        guard height > 0 else { return false }
        let needed = max(0, offset - realMax)
        guard needed < height - Self.epsilon || needed.isNaN else { return false }
        height = needed.isNaN || needed <= Self.epsilon ? 0 : needed
        return true
    }

    mutating func clear() { height = 0 }
}
