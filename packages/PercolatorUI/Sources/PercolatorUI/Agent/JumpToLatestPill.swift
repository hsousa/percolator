import SwiftUI

/// The pill's wording for a count (#850): "Latest" without new rows, else "N new". Spoken in full for VoiceOver.
enum JumpPillText {
    static func accessibilityLabel(unseen: Int, flagged: Bool, flagReason: String) -> String {
        var parts = [String(localized: "Latest", bundle: .module)]
        if unseen == 1 {
            parts.append(String(localized: "1 new row", bundle: .module))
        } else if unseen > 1 {
            parts.append(String(localized: "\(unseen) new rows", bundle: .module))
        }
        if flagged { parts.append(flagReason) }
        return parts.joined(separator: ", ")
    }
}

struct JumpToLatestPill: View {
    let unseen: Int
    let flagged: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Reduce Motion: a short fade, no scale or slide.
    private var motion: Animation { reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: Motion.toggleDuration) }

    var body: some View {
        Button(action: action) {
            Label {
                if unseen > 0 {
                    Text("\(unseen) new", bundle: .module)
                        .contentTransition(.numericText(value: Double(unseen)))
                } else {
                    Text("Latest", bundle: .module)
                }
            } icon: { Image(systemName: "arrow.down") }
        }
        .buttonStyle(.borderedProminent).controlSize(.small).clipShape(.capsule)
        .overlay(alignment: .topTrailing) {
            if flagged {
                Circle().fill(Color.accentColor).frame(width: 9, height: 9)
                    .overlay { Circle().strokeBorder(Color.platformWindowBackground, lineWidth: 2) }
                    .offset(x: 2, y: -2)
                    .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                    .accessibilityIdentifier("jump-to-latest-dot")
            }
        }
        .animation(motion, value: unseen)
        .animation(motion, value: flagged)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(JumpPillText.accessibilityLabel(
            unseen: unseen, flagged: flagged, flagReason: String(localized: "turn finished or question waiting", bundle: .module)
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
                JumpToLatestPill(unseen: JumpPillState.unseen(after: mirror.anchorID, in: rows), flagged: flagged, action: action)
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
