import SwiftUI

/// The composer bubble's sizes and gaps in one place (#947, #1071), shared by the Mac view and the iOS twin's logic.
/// macOS has no Dynamic Type: the field matches the transcript's prose (what you type matches the bubble it becomes) and
/// the toolbar row its metadata; iOS keeps `.body` / `.caption`.
enum ComposerMetrics {
    /// `+`, Stop and Send: one glass circle each, so the toolbar row's height never depends on what it shows.
    static let buttonSide: CGFloat = 26
    /// Between the bubble's sections (notice, strip, field, toolbar row) and the row's buttons and items.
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
    /// The bubble's padding at the sides and the bottom, to the window's edge.
    static let capsulePadding = Spacing.l
    /// The toolbar row's status items' height, whatever they show: capsules draw past their text without taking space.
    static let statusBarRowHeight: CGFloat = 20
    /// Every capsule in the row (tasks badge, plan-limit chip, critical gauge), inside it.
    static let statusBarCapsuleHeight = statusBarRowHeight - 2

    #if os(macOS)
    static let fieldSize: CGFloat = TranscriptType.defaultBodySize
    static let statusBarSize: CGFloat = 12
    static let statusBarFont = TranscriptType.metadata
    #else
    static let statusBarFont = Font.caption
    #endif
}
