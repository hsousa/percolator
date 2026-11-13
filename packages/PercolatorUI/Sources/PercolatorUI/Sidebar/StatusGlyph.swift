import Foundation
import PercolatorClient
import SwiftUI

/// How a row's state glyph looks: shape, colour role and label. Shape and colour both differ between states (never
/// colour alone). Pure, so the status language is tested without drawing.
struct StatusGlyphStyle: Equatable, Sendable {
    enum Shape: Equatable, Sendable { case none, spinner, dot, symbol(String) }
    enum Tone: Equatable, Sendable { case green, gray, orange, blue, purple, red }

    let shape: Shape
    let tone: Tone
    let label: LocalizedStringResource

    init(state: SidebarModel.GlyphState) {
        switch state {
        case .idle:
            (shape, tone, label) = (.none, .gray, LocalizedStringResource("Idle", bundle: #bundle))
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
            (shape, tone, label) = (.dot, .blue, LocalizedStringResource("Unread", bundle: #bundle))
        case .limited:
            (shape, tone, label) = (.symbol("chart.pie.fill"), .purple, LocalizedStringResource("Limit reached", bundle: #bundle))
        case .stopped:
            (shape, tone, label) = (.symbol("stop.fill"), .red, LocalizedStringResource("Stopped", bundle: #bundle))
        case .missing:
            (shape, tone, label) = (
                .symbol("exclamationmark.triangle.fill"), .gray, LocalizedStringResource("Workspace missing", bundle: #bundle)
            )
        }
    }

    /// The glyph's colour.
    var color: Color {
        switch tone {
        case .green: .green
        case .gray: .secondary
        case .orange: .statusWaiting
        case .blue: .blue
        case .purple: .purple
        case .red: .statusError
        }
    }
}

/// A row's state (a session's in its leading gutter, a project header's at its trailing edge, #589): spinner (working
/// green, creating gray), waiting `!`/`?`, unread dot, limit, stopped square, missing warning; nothing when idle. Fixed
/// size, so it never truncates. Decorative: the row's label says the state; the tooltip is the row's (the session row
/// puts it on the glyph too, outside its leaf).
public struct StatusGlyph: View {
    private let style: StatusGlyphStyle

    public init(_ state: SidebarModel.GlyphState) {
        style = StatusGlyphStyle(state: state)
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

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).resizable().scaledToFit().foregroundStyle(style.color)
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
