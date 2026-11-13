import Foundation

/// How tall a pending request's card body may grow (#583): text in it never truncates, so past the cap it scrolls
/// (`CappedScroll`) while the card's buttons stay put and the transcript keeps the rest of the surface.
enum PendingRequestLayout {
    /// Share of the agent surface the card bodies may take together.
    static let surfaceFraction = 0.45
    /// Floor for a short surface, so a small window still shows a usable body.
    static let minimumBodyHeight = 120.0
    /// An approval's description + request text: about 8 lines of callout monospace before it scrolls.
    static let approvalHeight = 160.0

    /// Each card body's cap when `requests` wait at once (they share the surface's share); nil before the surface is
    /// measured (no cap).
    static func bodyMaxHeight(surfaceHeight: Double, requests: Int) -> Double? {
        guard surfaceHeight > 0 else { return nil }
        return max(surfaceHeight * surfaceFraction / Double(max(requests, 1)), minimumBodyHeight)
    }

    static func approvalMaxHeight(bodyMaxHeight: Double?) -> Double {
        min(approvalHeight, bodyMaxHeight ?? approvalHeight)
    }
}
