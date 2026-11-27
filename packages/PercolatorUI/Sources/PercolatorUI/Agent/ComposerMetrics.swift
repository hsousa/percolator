import SwiftUI

/// The composer's and the status bar's sizes and gaps in one place (#947), shared by the Mac view and the iOS twin's logic.
/// macOS has no Dynamic Type: the field matches the transcript's prose (what you type matches the bubble it becomes) and
/// the bar its metadata; iOS keeps `.body` / `.caption`.
enum ComposerMetrics {
    /// + and Send/Stop: one square, so a single line centres between them and several sit level on the last line.
    static let buttonSide: CGFloat = 26
    /// Between the buttons and the field.
    static let inputGap = Spacing.m
    /// Above the bubble. None right under the Mac transcript, whose fading edge (#949) meets the composer; a banner or
    /// error above it, a composer with no transcript, and iOS (no fade yet) keep the capsule's padding.
    static func topPadding(meetsTranscript: Bool) -> CGFloat {
        #if os(macOS)
        meetsTranscript ? 0 : capsulePadding
        #else
        capsulePadding
        #endif
    }
    /// The capsule's padding at the sides (and the bottom while no bar follows).
    static let capsulePadding = Spacing.l
    /// With a status bar under it: the gap between the bubble and the bar, equal to the one below the bar so the bar
    /// sits evenly between the bubble and the window's edge.
    static let gapAboveBar = Spacing.l
    /// The gap under the bar, to the window's edge.
    static let gapBelowBar = Spacing.l
    /// The status bar's row height, whatever it shows: capsules draw past their text without taking space.
    static let statusBarRowHeight: CGFloat = 20
    /// Every capsule in the bar (tasks chip, plan-limit chip, critical gauge), inside the row.
    static let statusBarCapsuleHeight = statusBarRowHeight - 2

    #if os(macOS)
    static let fieldSize: CGFloat = TranscriptType.defaultBodySize
    static let statusBarSize: CGFloat = 12
    static let statusBarFont = TranscriptType.metadata
    #else
    static let statusBarFont = Font.caption
    #endif

    /// The capsule's bottom padding: `gapAboveBar` while a bar follows, else the capsule's own.
    static func bottomPadding(hasStatusBar: Bool) -> CGFloat { hasStatusBar ? gapAboveBar : capsulePadding }
}
