import SwiftUI

/// The pill's wording (#850, #939): "Latest", "N new", or "Needs your input" while a question card waits at the end.
/// Spoken in full for VoiceOver.
enum JumpPillText {
    static func title(_ content: JumpPillState.Content) -> String {
        switch content {
        case .latest: String(localized: "Latest", bundle: .module)
        case .unseen(let count): String(localized: "\(count) new", bundle: .module)
        case .needsInput: String(localized: "Needs your input", bundle: .module)
        }
    }

    static func accessibilityLabel(_ content: JumpPillState.Content, flagged: Bool, flagReason: String) -> String {
        if content == .needsInput { return title(content) }
        var parts = [String(localized: "Latest", bundle: .module)]
        if case .unseen(let unseen) = content {
            parts.append(unseen == 1 ? String(localized: "1 new row", bundle: .module)
                                     : String(localized: "\(unseen) new rows", bundle: .module))
        }
        if flagged { parts.append(flagReason) }
        return parts.joined(separator: ", ")
    }
}

struct JumpToLatestPill: View {
    let content: JumpPillState.Content
    let flagged: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Reduce Motion: a short fade, no scale or slide.
    private var motion: Animation { reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: Motion.toggleDuration) }

    private var unseen: Int { if case .unseen(let count) = content { count } else { 0 } }

    var body: some View {
        Group {
            if content == .needsInput {
                // The waiting glyph on the window's colour (orange on the accent fill would be unreadable).
                Button(action: action) {
                    HStack(spacing: Spacing.s) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.statusWaiting)
                        Text(verbatim: JumpPillText.title(content))
                        Image(systemName: "arrow.down")
                    }
                }
                .buttonStyle(.bordered)
            } else {
                Button(action: action) {
                    Label {
                        Text(verbatim: JumpPillText.title(content))
                            .contentTransition(.numericText(value: Double(unseen)))
                    } icon: { Image(systemName: "arrow.down") }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.small).clipShape(.capsule)
        // The button fills are translucent (the prominent one too in an inactive window): the material blurs the rows
        // behind so their text never collides with the label (#951).
        .background { Capsule().fill(.ultraThinMaterial).shadow(color: .black.opacity(0.15), radius: 4, y: 1) }
        .overlay(alignment: .topTrailing) {
            if flagged, content != .needsInput {
                Circle().fill(Color.accentColor).frame(width: 9, height: 9)
                    .overlay { Circle().strokeBorder(Color.platformWindowBackground, lineWidth: 2) }
                    .offset(x: 2, y: -2)
                    .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                    .accessibilityIdentifier("jump-to-latest-dot")
            }
        }
        .animation(motion, value: content)
        .animation(motion, value: flagged)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(JumpPillText.accessibilityLabel(
            content, flagged: flagged, flagReason: String(localized: "turn finished or question waiting", bundle: .module)
        ))
        .accessibilityIdentifier("jump-to-latest")
    }
}

/// Built only while the transcript is scrolled up (#850): holds the dot between its rows and the turn, so rows arriving
/// at the end never re-render the transcript. Gone at the end, the dot with it.
struct JumpToLatestHost: View {
    let mirror: JumpPillState.Mirror
    let rows: TranscriptRows
    let isTurnActive: Bool
    let hasPendingAsk: Bool
    let action: () -> Void
    @State private var flagged = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if mirror.isVisible {
                JumpToLatestPill(
                    content: JumpPillState.content(unseen: JumpPillState.unseen(after: mirror.anchorID, in: rows),
                                                   needsInput: JumpPillState.needsInput(in: rows)),
                    flagged: flagged, action: action
                )
                    .padding(.bottom, Spacing.m)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .onChange(of: isTurnActive) { old, new in
            flagged = JumpPillState.flag(flagged, turnWasActive: old, turnIsActive: new)
        }
        .onChange(of: hasPendingAsk) { old, new in
            flagged = JumpPillState.flag(flagged, hadAsk: old, hasAsk: new)
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
    }
}
