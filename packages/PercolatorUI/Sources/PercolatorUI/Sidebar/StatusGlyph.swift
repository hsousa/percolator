import Foundation
import PercolatorClient
import SwiftUI

/// How a row's state glyph looks: shape, colour role and label. Shape and colour both differ between states (never
/// colour alone). An idle session is a gray circle (#894: nothing is happening; where it runs is in the label and
/// tooltip, `kind`); any other state replaces it. Pure, so the status
/// language is tested without drawing.
struct StatusGlyphStyle: Equatable, Sendable {
    enum Shape: Equatable, Sendable { case none, spinner, ring, symbol(String), ringed(String) }
    enum Tone: Equatable, Sendable { case green, gray, faint, orange, blue, purple, red, teal }

    let shape: Shape
    let tone: Tone
    let label: LocalizedStringResource

    /// `ringsLanding`: work being landed gets a ring (`LandingGlyph.isRinged`).
    init(state: SidebarModel.GlyphState, kind: SidebarModel.Kind? = nil, ringsLanding: Bool = LandingGlyph.alwaysRinged) {
        switch state {
        case .idle:
            switch kind {
            case .root?:
                (shape, tone, label) = (.ring, .faint, LocalizedStringResource("Project root", bundle: #bundle))
            case .worktree?:
                (shape, tone, label) = (.ring, .faint, LocalizedStringResource("Worktree", bundle: #bundle))
            case nil:
                (shape, tone, label) = (.none, .gray, LocalizedStringResource("Idle", bundle: #bundle))
            }
        case .working:
            (shape, tone, label) = (.spinner, .green, LocalizedStringResource("Working", bundle: #bundle))
        case .creating:
            (shape, tone, label) = (.spinner, .gray, LocalizedStringResource("Creating", bundle: #bundle))
        case .waitingApproval:
            (shape, tone, label) = (
                .symbol("exclamationmark.circle.fill"), .orange, LocalizedStringResource("Waiting for approval", bundle: #bundle)
            )
        case .waitingQuestion:
            (shape, tone, label) = (
                .symbol("questionmark.circle.fill"), .orange, LocalizedStringResource("Waiting for an answer", bundle: #bundle)
            )
        case .unread:
            (shape, tone, label) = (
                .symbol("checkmark.circle.fill"), .blue, LocalizedStringResource("Unread", bundle: #bundle)
            )
        case .limited:
            (shape, tone, label) = (.symbol("chart.pie.fill"), .purple, LocalizedStringResource("Limit reached", bundle: #bundle))
        case .stopped:
            (shape, tone, label) = (.symbol("stop.fill"), .red, LocalizedStringResource("Stopped", bundle: #bundle))
        case .missing:
            (shape, tone, label) = (
                .symbol("exclamationmark.triangle.fill"), .gray, LocalizedStringResource("Workspace missing", bundle: #bundle)
            )
        case .done:
            (shape, tone, label) = (.symbol("checkmark.circle.fill"), .green, LocalizedStringResource("Done", bundle: #bundle))
        case .blocked:
            (shape, tone, label) = (.symbol("pause.circle.fill"), .orange, LocalizedStringResource("Blocked", bundle: #bundle))
        case .failed:
            (shape, tone, label) = (.symbol("xmark.circle.fill"), .red, LocalizedStringResource("Failed", bundle: #bundle))
        case .handoff:
            (shape, tone, label) = (
                .symbol("arrow.uturn.left.circle.fill"), .teal, LocalizedStringResource("Your turn", bundle: #bundle)
            )
        case .building:
            (shape, tone, label) = (.symbol("hammer"), .gray, LocalizedStringResource("Building", bundle: #bundle))
        case .queued:
            (shape, tone, label) = (.symbol("hourglass"), .gray, LocalizedStringResource("Queued", bundle: #bundle))
        case .mergeQueued:
            (shape, tone, label) = (.symbol(LandingGlyph.symbol), .gray, LocalizedStringResource("In the merge queue", bundle: #bundle))
        case .merging:
            (shape, tone, label) = (
                ringsLanding ? .ringed(LandingGlyph.symbol) : .symbol(LandingGlyph.symbol), .green,
                LocalizedStringResource("Landing", bundle: #bundle)
            )
        case .background:
            (shape, tone, label) = (
                .symbol(RunningTasksPresentation.symbol), .gray, LocalizedStringResource("Background work running", bundle: #bundle)
            )
        }
    }

    /// The glyph's colour. Green is darkened in light mode: system green is too pale on the sidebar's gray. The idle ring
    /// is as soft as the tree lines.
    func color(in scheme: ColorScheme, tertiaryIdle: Bool = false) -> Color {
        switch tone {
        case .green: scheme == .light ? Color.statusSuccess.mix(with: .black, by: 0.25) : .statusSuccess
        case .faint: tertiaryIdle ? .platformTertiaryLabel : Color.secondary.opacity(SidebarMetrics.treeLineOpacity)
        case .gray: .secondary
        case .orange: .statusWaiting
        case .blue: .blue
        case .purple: .purple
        case .red: .statusError
        case .teal: .teal
        }
    }
}

/// A row's state (a session's in its leading gutter, a project header's at its trailing edge, #589): spinner (working
/// green, creating gray), waiting `!`/`?`, unread dot, limit, stopped square, missing warning, background work (gray
/// tasks icon); when idle, a gray circle
/// for a session (`kind`), else nothing. Fixed size, so it never truncates; `reservesSpace` keeps its square even
/// when it draws nothing (the gutter, so the text never shifts). Decorative: the row's label says the state; the tooltip
/// is the row's (the session row puts it on the glyph too, outside its leaf). Its size is the `sidebarGeometry`'s.
public struct StatusGlyph: View {
    private let state: SidebarModel.GlyphState
    private let kind: SidebarModel.Kind?
    private let reservesSpace: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.sidebarGeometry) private var geometry
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    private var style: StatusGlyphStyle {
        StatusGlyphStyle(
            state: state, kind: kind,
            ringsLanding: LandingGlyph.isRinged(differentiateWithoutColor: differentiateWithoutColor))
    }

    public init(_ state: SidebarModel.GlyphState, kind: SidebarModel.Kind? = nil, reservesSpace: Bool = false) {
        self.state = state
        self.kind = kind
        self.reservesSpace = reservesSpace
    }

    public var body: some View {
        Group {
            switch style.shape {
            case .none:
                // A modified EmptyView takes no room: only a clear square keeps the gutter's width.
                if reservesSpace { Color.clear } else { EmptyView() }
            case .spinner:
                GlyphSpinner(color: style.color(in: scheme))
            case .ring:
                // The spinner's ring at rest: same size and stroke, so idle and working read as one family.
                Circle().strokeBorder(style.color(in: scheme, tertiaryIdle: geometry.tertiaryIdleRing), lineWidth: SidebarMetrics.spinnerLineWidth)
            case .symbol(let name):
                symbol(name)
            case .ringed(let name):
                RingedSymbol(name: name, side: geometry.glyph).foregroundStyle(style.color(in: scheme))
            }
        }
        .frame(width: geometry.glyph, height: geometry.glyph)
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).resizable().scaledToFit().foregroundStyle(style.color(in: scheme))
    }
}
