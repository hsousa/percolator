import SwiftUI

extension ShapeStyle where Self == Color {
    /// Added lines in a diff (used at low opacity behind a `+` gutter; never the only cue).
    public static var diffAdded: Color { Color("DiffAdded", bundle: .module) }
    /// Removed lines in a diff (used at low opacity behind a `−` gutter; never the only cue).
    public static var diffRemoved: Color { Color("DiffRemoved", bundle: .module) }
    /// A modified file's mark (Files tab `M`; the letter, never the colour alone, carries it). A fixed system colour.
    public static var diffModified: Color { .orange }
}

extension ShapeStyle where Self == Color {
    /// Percolator's own teal (the icon's), for what is Percolator's voice (the transcript's activity line, #654): darker
    /// in light mode so text reads (about 5.9:1 on white), the icon's lighter teal in dark mode. Never a status.
    public static var brand: Color { Color("Brand", bundle: .module) }
}

extension ShapeStyle where Self == Color {
    /// Status that needs the person's attention (waiting on them, an account to sign in again or re-pin). A fixed system
    /// colour, never tinted (design system: status colours).
    public static var statusWaiting: Color { .orange }
    /// `statusWaiting` as text: a darker orange in light mode so small text stays readable (about 4.7:1 on white),
    /// system orange in dark mode. Fills, rings and badges keep `statusWaiting`.
    public static var statusWaitingText: Color { Color("StatusWaitingText", bundle: .module) }
    /// Status that went wrong (a stopped agent, a failed action, critical usage). A fixed system colour, never tinted.
    public static var statusError: Color { .red }
    /// Something open or going well (an open issue or pull request). A fixed system colour, never tinted.
    public static var statusSuccess: Color { .green }
    /// Something finished by merging or completing (a merged pull request, a closed-as-done issue). A fixed system colour,
    /// never tinted.
    public static var statusMerged: Color { .purple }
}

/// The base tokens (#1438): the values the transcript (`TranscriptStyle`) and panels (`PanelGeometry`, `PanelTint`)
/// both draw with, so the two never drift. Only what both really use lives here; status colours are the `status*`
/// colours above. Spec: `docs/internals/transcript-style.md`.
public enum BaseTokens {
    /// The square slot a mark (a transcript line's or card row's glyph, a panel row's or card's icon) centres in.
    public static let markSlot: CGFloat = 20
    /// Every card's and content block's corner radius (transcript cards, request cards, code blocks, panel Mac cards).
    public static let cardCornerRadius: CGFloat = 12
    /// A card's or content block's outline: the label colour at this opacity.
    public static let hairlineOpacity = 0.1
    /// A card's header band: the label colour at this opacity.
    public static let bandOpacity = 0.04
    /// A tinted (status) band's or pill's fill: the status colour at this opacity.
    public static let tintedFillOpacity = 0.14

    /// `hairlineOpacity` of the label colour.
    public static var hairline: Color { .primary.opacity(hairlineOpacity) }
    /// `bandOpacity` of the label colour.
    public static var band: Color { .primary.opacity(bandOpacity) }
}
