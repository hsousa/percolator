/// The soft edge at the transcript's bottom (#949): rows scrolled below the composer's edge ease out instead of being
/// cut. Pinned to the bottom it is off (the view looks as before); it ramps in over one band of content below the edge.
/// Pure: offsets on the scroll axis (0 = top).
enum TranscriptBottomFade {
    /// Height of the fade, points.
    static let band = 36.0

    /// 0 at the bottom (or past it), 1 once a band of content lies below the edge.
    static func strength(distanceBelow distance: Double) -> Double {
        guard !distance.isNaN else { return 0 }
        return min(1, max(0, distance / band))
    }

    /// Content below the viewport's bottom edge.
    static func distanceBelow(offset: Double, contentHeight: Double, containerHeight: Double) -> Double {
        max(0, contentHeight - offset - containerHeight)
    }

    /// Gradient stops for a mask over a view `height` tall, in unit space from the bottom edge (0) upward: alpha
    /// `1 - strength` at the edge to opaque one band up.
    static func maskStops(height: Double, strength: Double) -> (locations: [Double], alphas: [Double]) {
        let top = height > 0 ? min(1, band / height) : 1
        return ([0, top], [1 - strength, 1])
    }
}
