import SwiftUI

/// The pending-card chrome (#939): what the question card is made of, and what approvals, spawn approvals and held
/// messages adopt next. Colours are the label colour at fixed opacities, so light and dark follow the appearance.
enum PendingCardStyle {
    static let cornerRadius = BaseTokens.cardCornerRadius
    /// Hairlines between the card's sections and around it.
    static let hairline = BaseTokens.hairline
    /// The header band's and the preview pane's fill.
    static let band = BaseTokens.band
    static let hover = Color.primary.opacity(0.03)
    static let buttonFill = Color.primary.opacity(0.07)
    static let horizontalPadding = 18.0
    static let rowVerticalPadding = 12.0
}

/// Above a pending card: the waiting glyph and a "Needs your input" pill. Nothing beside it.
struct PendingChip: View {
    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.statusWaiting).font(.title3)
                .accessibilityHidden(true)
            Text("Needs your input", bundle: .module)
                .font(TranscriptType.metadata.weight(.medium))
                .foregroundStyle(.statusWaitingText)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Color.statusWaiting.opacity(BaseTokens.tintedFillOpacity), in: .capsule)
        }
        .padding(.leading, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pending-chip")
    }
}

/// A card's frame: hairline border, rounded, sections stacked with nothing between them (each draws its own hairline).
struct PendingCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .clipShape(.rect(cornerRadius: PendingCardStyle.cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: PendingCardStyle.cornerRadius).strokeBorder(PendingCardStyle.hairline))
    }
}

/// A 1 pt line between sections.
struct PendingCardHairline: View {
    var body: some View {
        Rectangle().fill(PendingCardStyle.hairline).frame(height: 1).accessibilityHidden(true)
    }
}

/// The header band: an uppercase eyebrow and the text in full (never truncated, #583).
struct PendingCardHeader: View {
    let eyebrow: String?
    let text: String
    var textID: String?
    /// False under tabs: the band then takes the card's own background (the current tab opens into it).
    var filled = true

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            if let eyebrow, !eyebrow.isEmpty {
                Text(verbatim: eyebrow.uppercased())
                    .font(.subheadline.weight(.semibold)).kerning(0.3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            InlineMarkdownText(text).font(TranscriptType.prose)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier(textID ?? "")
        }
        .padding(.horizontal, PendingCardStyle.horizontalPadding)
        .padding(.vertical, 14)
        .background(filled ? PendingCardStyle.band : .clear, in: Rectangle())
    }
}

/// A key hint ("esc", "⌘", "↩", "1"). `onAccent`: drawn on a prominent button.
struct Keycap: View {
    let key: String
    var onAccent = false

    var body: some View {
        Text(verbatim: key)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(onAccent ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(onAccent ? Color.white.opacity(0.2) : Color.primary.opacity(0.06), in: .rect(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(onAccent ? Color.white.opacity(0.25) : PendingCardStyle.hairline))
            .accessibilityHidden(true)
    }
}

/// The footer's buttons: a filled pill, prominent = accent. Keycaps ride in the label (hidden on iOS).
struct PendingCardButtonStyle: ButtonStyle {
    var prominent = false
    var destructive = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(prominent ? AnyShapeStyle(Color.white) : destructive ? AnyShapeStyle(Color.statusError) : AnyShapeStyle(.primary))
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .background(prominent ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(PendingCardStyle.buttonFill), in: .rect(cornerRadius: 8))
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
            .contentShape(.rect(cornerRadius: 8))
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

    var body: some View {
        VStack(spacing: 0) {
            PendingCardHairline()
            ViewThatFits(in: .horizontal) {
                row
                row.environment(\.pendingCardHidesKeys, true)
            }
            .padding(.leading, PendingCardStyle.horizontalPadding)
            .padding(.trailing, 14)
            .padding(.vertical, 12)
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

    var body: some View {
        Group {
            if multi {
                RoundedRectangle(cornerRadius: 6)
                    .fill(selected ? Color.accentColor : .clear)
                    .overlay {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.34), lineWidth: 1.5)
                    }
                    .overlay {
                        if selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) }
                    }
            } else {
                Circle()
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.34), lineWidth: selected ? 6 : 1.5)
            }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}

/// The "Recommended" pill beside an option's label.
struct RecommendedPill: View {
    var body: some View {
        Text("Recommended", bundle: .module)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(Color.accentColor.opacity(0.12), in: .capsule)
    }
}
