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
