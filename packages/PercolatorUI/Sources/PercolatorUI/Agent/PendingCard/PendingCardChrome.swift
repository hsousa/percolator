import SwiftUI

/// The request-card chrome (#939, #1442): what approvals, spawn plans, held messages and questions are made of, read
/// from `\.transcriptStyle.requestCard`: the card frame (no fill, hairline at the card radius), a header band tinted
/// with the needs-you colour and a "Needs you" pill while the card waits, every section inset by the card padding.
/// A question record's read-only cards use the same pieces without the emphasis (the plain card band).
extension PanelTint.Role {
    /// The matching `status*` colour (the band's and the pill's tint) and the colour of text on it.
    var statusColors: (tint: Color, text: Color) {
        switch self {
        case .attention: (.statusWaiting, .statusWaitingText)
        case .error: (.statusError, .statusError)
        case .success: (.statusSuccess, .statusSuccess)
        case .merged: (.statusMerged, .statusMerged)
        case .info: (.accentColor, .accentColor)
        case .neutral: (.secondary, .secondary)
        }
    }
}

/// The emphasis in a waiting card's header: "Needs you" on the tint.
struct NeedsYouPill: View {
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        let request = style.requestCard
        let colors = request.tint.statusColors
        Text("Needs you", bundle: .module)
            .font(TranscriptType.metadata.weight(.medium))
            .foregroundStyle(colors.text)
            .padding(.horizontal, request.pillHorizontalPadding)
            .padding(.vertical, request.pillVerticalPadding)
            .background(colors.tint.opacity(request.tintOpacity), in: .capsule)
            .fixedSize()
            .accessibilityIdentifier("request-needs-you")
    }
}

/// A card's frame: hairline border, rounded, sections stacked with nothing between them (each draws its own hairline).
/// No tint: its body is the surface's own background (`.background`), which the current question tab fills with too,
/// so the tab opens into the card.
struct PendingCard<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        let card = style.requestCard.card
        VStack(alignment: .leading, spacing: 0) { content }
            .background(.background)
            .clipShape(.rect(cornerRadius: card.cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: card.cornerRadius).strokeBorder(Color.primary.opacity(card.hairlineOpacity)))
    }
}

/// A 1 pt line between sections.
struct PendingCardHairline: View {
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        Rectangle().fill(Color.primary.opacity(style.requestCard.card.hairlineOpacity)).frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// The header band: the "Needs you" pill (`needsYou`: the card waits on the person) with an uppercase eyebrow, then the
/// text in full (never truncated, #583), inset by the card padding. The band: the needs-you tint while waiting, else
/// the plain card band (`filled`) or none (under tabs, which carry the band).
struct PendingCardHeader: View {
    let eyebrow: String?
    let text: String
    var textID: String?
    /// False under tabs: no band, the card's own background shows (the current tab, filled with it, opens into it).
    var filled = true
    /// The card waits on the person: the tinted band and the pill.
    var needsYou = false
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        let padding = style.requestCard.card.padding
        VStack(alignment: .leading, spacing: Spacing.xs) {
            let eyebrow = eyebrow.flatMap { $0.isEmpty ? nil : $0 }
            if needsYou || eyebrow != nil {
                HStack(alignment: .center, spacing: Spacing.m) {
                    if needsYou { NeedsYouPill() }
                    if let eyebrow {
                        Text(verbatim: eyebrow.uppercased())
                            .font(.subheadline.weight(.semibold)).kerning(0.3)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            InlineMarkdownText(text).font(TranscriptType.prose)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier(textID ?? "")
        }
        .padding(padding)
        .background(band, in: Rectangle())
    }

    private var band: Color {
        if needsYou { return RequestCardBand.color(style.requestCard.band(pending: true)) }
        return filled ? RequestCardBand.color(style.requestCard.band(pending: false)) : .clear
    }
}

/// A request card's band as a colour.
enum RequestCardBand {
    static func color(_ band: TranscriptStyle.RequestCard.Band) -> Color {
        switch band {
        case .needsYou(let role, let opacity): role.statusColors.tint.opacity(opacity)
        case .plain(let opacity): Color.primary.opacity(opacity)
        }
    }
}

/// A key hint ("esc", "⌘", "↩", "1"). `onAccent`: drawn on a prominent button.
struct Keycap: View {
    let key: String
    var onAccent = false
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        Text(verbatim: key)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(onAccent ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(onAccent ? Color.white.opacity(card.onAccentFillOpacity) : Color.primary.opacity(card.keyCapFillOpacity),
                        in: .rect(cornerRadius: card.keyCapCornerRadius))
            .overlay(RoundedRectangle(cornerRadius: card.keyCapCornerRadius)
                .strokeBorder(onAccent ? Color.white.opacity(card.onAccentBorderOpacity) : Color.primary.opacity(card.card.hairlineOpacity)))
            .accessibilityHidden(true)
    }

    private var card: TranscriptStyle.RequestCard { style.requestCard }
}

/// The footer's buttons: a filled pill, prominent = accent. Keycaps ride in the label (hidden on iOS).
struct PendingCardButtonStyle: ButtonStyle {
    var prominent = false
    var destructive = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.transcriptStyle) private var style

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(prominent ? AnyShapeStyle(Color.white) : destructive ? AnyShapeStyle(Color.statusError) : AnyShapeStyle(.primary))
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .background(prominent ? AnyShapeStyle(Color.accentColor)
                : AnyShapeStyle(Color.primary.opacity(style.requestCard.buttonFillOpacity)),
                        in: .rect(cornerRadius: style.requestCard.controlCornerRadius))
            .opacity(isEnabled ? (configuration.isPressed ? style.requestCard.pressedOpacity : 1) : style.requestCard.disabledOpacity)
            // Touch: a finger-sized hit area around the pill (the pill keeps its size).
            .frame(minWidth: style.requestCard.minHitTarget, minHeight: style.requestCard.minHitTarget)
            .contentShape(.rect)
    }
}

/// A footer button's label: the title and its keys (Mac only: no keyboard hints on iOS).
struct PendingCardButtonLabel: View {
    let title: Text
    var keys: [String] = []
    var onAccent = false
    @Environment(\.pendingCardHidesKeys) private var hidesKeys

    var body: some View {
        ZStack {
            HStack(spacing: Spacing.s) {
                // Never broken mid-word: a narrow footer drops the keys instead.
                title.lineLimit(1).fixedSize()
                #if os(macOS)
                if !keys.isEmpty && !hidesKeys {
                    HStack(spacing: 2) { ForEach(keys, id: \.self) { Keycap(key: $0, onAccent: onAccent) } }
                }
                #endif
            }
            #if os(macOS)
            // A keycap's height with or without keys: they follow focus, and the card (a transcript row) must not (#952).
            Keycap(key: "↩").hidden().frame(width: 0).accessibilityHidden(true)
            #endif
        }
    }
}

extension EnvironmentValues {
    /// Set by a footer too narrow for its buttons with their keys.
    @Entry var pendingCardHidesKeys = false
}

/// The footer: a leading slot (a link, a destructive button), then the secondary and primary buttons trailing.
/// Too narrow for that: the buttons lose their key hints (the shortcuts still work).
struct PendingCardFooter<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        VStack(spacing: 0) {
            PendingCardHairline()
            ViewThatFits(in: .horizontal) {
                row
                row.environment(\.pendingCardHidesKeys, true)
            }
            .padding(style.requestCard.card.padding)
        }
    }

    private var row: some View {
        HStack(spacing: 10) {
            leading
            Spacer(minLength: Spacing.s)
            trailing
        }
    }
}

/// A radio (single choice) or square check (multi-select), the option rows' control.
struct PendingChoiceMark: View {
    let selected: Bool
    let multi: Bool
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        let border = selected ? Color.accentColor : Color.primary.opacity(style.requestCard.controlBorderOpacity)
        Group {
            if multi {
                RoundedRectangle(cornerRadius: style.requestCard.checkboxCornerRadius)
                    .fill(selected ? Color.accentColor : .clear)
                    .overlay {
                        RoundedRectangle(cornerRadius: style.requestCard.checkboxCornerRadius).strokeBorder(border, lineWidth: 1.5)
                    }
                    .overlay {
                        if selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) }
                    }
            } else {
                Circle()
                    .strokeBorder(border, lineWidth: selected ? 6 : 1.5)
            }
        }
        .frame(width: style.line.markSlot, height: style.line.markSlot)
        .accessibilityHidden(true)
    }
}

/// The "Recommended" pill beside an option's label.
struct RecommendedPill: View {
    @Environment(\.transcriptStyle) private var style

    var body: some View {
        Text("Recommended", bundle: .module)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(Color.accentColor.opacity(style.requestCard.accentFillOpacity), in: .capsule)
    }
}
