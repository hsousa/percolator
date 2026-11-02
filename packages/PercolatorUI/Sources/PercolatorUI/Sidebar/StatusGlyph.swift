import Foundation
import PercolatorClient
import SwiftUI

/// How a row's state glyph looks: shape, colour role and label. Shape and colour both differ between states (never
/// colour alone); a selected row inverts it. Pure, so the status language is tested without drawing.
struct StatusGlyphStyle: Equatable, Sendable {
    enum Shape: Equatable, Sendable { case none, spinner, dot, symbol(String) }
    enum Tone: Equatable, Sendable { case green, gray, orange, blue, purple, red, white, yellowOnDark }

    let shape: Shape
    let tone: Tone
    let label: LocalizedStringResource

    init(state: SidebarModel.GlyphState, selected: Bool) {
        let base: Tone
        switch state {
        case .idle:
            (shape, base, label) = (.none, .gray, LocalizedStringResource("Idle", bundle: #bundle))
        case .working:
            (shape, base, label) = (.spinner, .green, LocalizedStringResource("Working", bundle: #bundle))
        case .creating:
            (shape, base, label) = (.spinner, .gray, LocalizedStringResource("Creating", bundle: #bundle))
        case .waitingApproval:
            (shape, base, label) = (
                .symbol("exclamationmark.circle.fill"), .orange, LocalizedStringResource("Waiting for approval", bundle: #bundle)
            )
        case .waitingQuestion:
            (shape, base, label) = (
                .symbol("questionmark.circle.fill"), .orange, LocalizedStringResource("Waiting for an answer", bundle: #bundle)
            )
        case .unread:
            (shape, base, label) = (.dot, .blue, LocalizedStringResource("Unread", bundle: #bundle))
        case .limited:
            (shape, base, label) = (.symbol("chart.pie.fill"), .purple, LocalizedStringResource("Limit reached", bundle: #bundle))
        case .stopped:
            (shape, base, label) = (.symbol("stop.fill"), .red, LocalizedStringResource("Stopped", bundle: #bundle))
        case .missing:
            (shape, base, label) = (
                .symbol("exclamationmark.triangle.fill"), .gray, LocalizedStringResource("Workspace missing", bundle: #bundle)
            )
        }
        if selected {
            tone = base == .orange ? .yellowOnDark : .white
        } else {
            tone = base
        }
    }

    /// The glyph's colour; `yellowOnDark` is the yellow fill (its mark is drawn dark, see `StatusGlyph`).
    var color: Color {
        switch tone {
        case .green: .green
        case .gray: .secondary
        case .orange: .statusWaiting
        case .blue: .blue
        case .purple: .purple
        case .red: .statusError
        case .white: .white
        case .yellowOnDark: .yellow
        }
    }
}

/// A row's state at its trailing edge: spinner (working green, creating gray), waiting `!`/`?`, unread dot, limit,
/// stopped square, missing warning; nothing when idle. Fixed size, so it never truncates. Decorative:
/// the row's label says the state, and its tooltip (no tooltip of its own, which would hide the row's elapsed time).
public struct StatusGlyph: View {
    private let style: StatusGlyphStyle

    public init(_ state: SidebarModel.GlyphState, selected: Bool) {
        style = StatusGlyphStyle(state: state, selected: selected)
    }

    public var body: some View {
        Group {
            switch style.shape {
            case .none:
                EmptyView()
            case .spinner:
                GlyphSpinner(color: style.color)
            case .dot:
                Circle().fill(style.color).frame(width: SidebarMetrics.unreadDot, height: SidebarMetrics.unreadDot)
            case .symbol(let name):
                symbol(name)
            }
        }
        .frame(width: SidebarMetrics.glyph, height: SidebarMetrics.glyph)
        .fixedSize()
        .accessibilityHidden(true)
    }

    @ViewBuilder private func symbol(_ name: String) -> some View {
        let image = Image(systemName: name).resizable().scaledToFit()
        if style.tone == .yellowOnDark {
            image.symbolRenderingMode(.palette).foregroundStyle(.black, style.color)
        } else {
            image.foregroundStyle(style.color)
        }
    }
}

/// An open arc turning once a second; under Reduce Motion it stands still (still an arc, so still not a dot).
struct GlyphSpinner: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func isPaused(reduceMotion: Bool) -> Bool { reduceMotion }

    /// The arc's angle in degrees at `date`: one turn a second, 0 under Reduce Motion.
    nonisolated static func rotation(at date: Date, reduceMotion: Bool) -> Double {
        guard !reduceMotion else { return 0 }
        return date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
    }

    var body: some View {
        TimelineView(.animation(paused: Self.isPaused(reduceMotion: reduceMotion))) { context in
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(color, style: StrokeStyle(lineWidth: SidebarMetrics.spinnerLineWidth, lineCap: .round))
                .rotationEffect(.degrees(Self.rotation(at: context.date, reduceMotion: reduceMotion)))
                .padding(SidebarMetrics.spinnerLineWidth / 2)
        }
    }
}
