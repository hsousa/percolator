import SwiftUI
#if os(iOS)
import UIKit
#endif

/// The composer bubble's sizes and gaps in one place (#947, #1071), shared by the Mac view and the iOS twin's logic.
/// macOS has no Dynamic Type: the field matches the transcript's prose (what you type matches the bubble it becomes) and
/// the toolbar row its metadata; iOS keeps `.body` / `.caption`.
enum ComposerMetrics {
    /// `+`, Stop and Send: one glass circle each, so the toolbar row's height never depends on what it shows (iOS: touch
    /// targets, #1075).
    #if os(macOS)
    static let buttonSide: CGFloat = 26
    #else
    static let buttonSide: CGFloat = 36
    #endif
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
    #if os(macOS)
    static let statusBarRowHeight: CGFloat = 22
    #else
    static let statusBarRowHeight: CGFloat = 26
    #endif
    /// Every capsule in the row (tasks badge, plan-limit chip, critical gauge), inside it.
    static let statusBarCapsuleHeight = statusBarRowHeight - 2

    #if os(macOS)
    static let fieldSize: CGFloat = TranscriptType.defaultBodySize
    /// The toolbar row's text: a step above the transcript's metadata, to sit with the 26 pt buttons.
    static let statusBarSize: CGFloat = 13
    static let statusBarFont = Font.system(size: statusBarSize)
    /// The provider's mark in the settings chip and the context ring, sized with the row's text.
    static let statusBarGlyph: CGFloat = 16
    #else
    static let statusBarFont = Font.subheadline
    static let statusBarGlyph: CGFloat = 18
    /// The iOS field's text style (17 pt at the default size, scaled with Dynamic Type, #1075).
    static let fieldTextStyle = UIFont.TextStyle.body
    /// Above and below the iOS field's text, inside the bubble.
    static let fieldVerticalInset: CGFloat = 6
    #endif
}
