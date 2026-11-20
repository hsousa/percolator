import CoreGraphics

/// A streaming reply's new text fading in (#233): each chunk that lands adds a band (the text after where the last
/// shown layout ended) that goes from clear to opaque over `duration`, on its own clock, so a chunk landing mid-fade
/// never pops the band before it. Heights never animate: the row is its new height at once, only opacity changes.
/// Pure: times are `Duration`s since any origin (the cell reads its clock); geometry is the row's, as drawn.
struct StreamingReveal: Equatable {
    /// Where drawn content ends in reading order: the last line's band and how far its ink reaches.
    struct Frontier: Equatable {
        var top: Double
        var bottom: Double
        var trailing: Double

        /// Same line: bottoms within this many points.
        static let lineTolerance = 0.5

        /// `other` ends later in reading order: on a lower line, or further along the same one.
        func isBefore(_ other: Frontier) -> Bool {
            if abs(bottom - other.bottom) <= Self.lineTolerance { return trailing < other.trailing - Self.lineTolerance }
            return bottom < other.bottom
        }

        /// The area at or before this frontier in reading order: everything above its line, and its line up to
        /// `trailing` (unbounded sideways: whatever the row draws left of its column).
        var through: [CGRect] {
            [CGRect(x: -Self.far, y: -Self.far, width: 2 * Self.far, height: top + Self.far),
             CGRect(x: -Self.far, y: top, width: trailing + Self.far, height: bottom - top)]
        }

        /// The area after this frontier: its line past `trailing`, and everything below its line.
        var after: [CGRect] {
            [CGRect(x: trailing, y: top, width: Self.far, height: bottom - top),
             CGRect(x: -Self.far, y: bottom, width: 2 * Self.far, height: Self.far)]
        }

        private static let far = 1_000_000.0
    }

    /// A chunk's new content: what follows `after`, appearing from `start`.
    struct Band: Equatable {
        let after: Frontier
        let start: Duration
    }

    /// One drawing pass: the content after `after` (nil: from the top) up to `through` (nil: to the end), at `alpha`.
    struct Pass: Equatable {
        let after: Frontier?
        let through: Frontier?
        let alpha: Double

        /// Whether content between `top` and `bottom` (row y) can fall in this pass: from `after`'s line down to
        /// `through`'s line bottom.
        func touches(top: Double, bottom: Double) -> Bool {
            bottom > (after?.top ?? -.infinity) && top < (through?.bottom ?? .infinity)
        }
    }

    let duration: Duration
    private(set) var bands: [Band] = []

    /// More bands than this (chunks faster than `duration / maxBands`): the oldest shows opaque at once.
    static let maxBands = 8

    init(duration: Duration = .milliseconds(Int(Motion.toggleDuration * 1000))) {
        self.duration = duration
    }

    /// A newer version of the row landed: what came after `old` (the frontier of the layout shown until now) fades in
    /// from `now`. Nothing new when either is unknown or `new` doesn't end later (a rewrap, a shrink): the row shows
    /// as laid out. Finished bands are dropped.
    mutating func land(old: Frontier?, new: Frontier?, at now: Duration) {
        settle(at: now)
        // A band starting at or past the new end (a rewrap, a shrink) has nothing left to fade.
        if let new { bands.removeAll { !$0.after.isBefore(new) } }
        guard let old, let new, old.isBefore(new) else { return }
        // A band older than one still fading but no earlier in the text (the text shrank since) can't be ordered:
        // they would overlap, so the shrunk ones go opaque.
        bands.removeAll { !$0.after.isBefore(old) && $0.after != old }
        bands.append(Band(after: old, start: now))
        if bands.count > Self.maxBands { bands.removeFirst(bands.count - Self.maxBands) }
    }

    /// Everything opaque from now (another row, Reduce Motion, the reveal turned off).
    mutating func reset() { bands = [] }

    /// Some band still fading at `now`: the cell keeps redrawing.
    func isAnimating(at now: Duration) -> Bool { bands.contains { alpha(of: $0, at: now) < 1 } }

    /// The passes that draw the row at `now`: the settled content opaque, then each band at its opacity. One opaque
    /// pass over everything when nothing fades.
    func passes(at now: Duration) -> [Pass] {
        let fading = bands.filter { alpha(of: $0, at: now) < 1 }
        guard let first = fading.first else { return [Pass(after: nil, through: nil, alpha: 1)] }
        var passes = [Pass(after: nil, through: first.after, alpha: 1)]
        for (index, band) in fading.enumerated() {
            let next = index + 1 < fading.count ? fading[index + 1].after : nil
            passes.append(Pass(after: band.after, through: next, alpha: alpha(of: band, at: now)))
        }
        return passes
    }

    /// Ease-out cubic over `duration` from the band's start.
    func alpha(of band: Band, at now: Duration) -> Double {
        guard duration > .zero else { return 1 }
        let progress = min(max((now - band.start) / duration, 0), 1)
        let rest = 1 - progress
        return 1 - rest * rest * rest
    }

    /// Drops the bands opaque by `now` (the cell, each frame).
    mutating func settle(at now: Duration) {
        let reveal = self
        bands.removeAll { reveal.alpha(of: $0, at: now) >= 1 }
    }
}

extension RowLayout {
    /// Where this layout's drawn content ends (`StreamingReveal.Frontier`), in row coordinates as `y` maps them (the
    /// cell's fold geometry): the last text line by reading order, or a piece without text (a rule, an image) when
    /// it ends lower. `shown` = the pieces drawn in the cell's state. nil when nothing is drawn.
    func revealFrontier(shown: (PlacedPiece) -> Bool, y: (Double) -> Double) -> StreamingReveal.Frontier? {
        var frontier: StreamingReveal.Frontier?
        func take(_ candidate: StreamingReveal.Frontier) {
            if frontier.map({ $0.isBefore(candidate) }) ?? true { frontier = candidate }
        }
        for placed in pieces where shown(placed) {
            if placed.layout.texts.isEmpty {
                let top = y(placed.origin.y)
                take(.init(top: top, bottom: y(placed.origin.y + placed.layout.height), trailing: context.width))
                continue
            }
            for text in placed.layout.texts {
                let x = placed.origin.x + text.origin.x, top = placed.origin.y + text.origin.y
                for line in text.layout.lines {
                    take(.init(top: y(top + line.top), bottom: y(top + line.bottom), trailing: x + line.origin.x + line.width))
                }
            }
        }
        return frontier
    }
}
