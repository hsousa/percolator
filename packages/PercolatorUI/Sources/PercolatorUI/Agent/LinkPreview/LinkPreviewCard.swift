import SwiftUI

/// A clicked link's card (`linkPreviews` popover): state glyph, heading, title, detail, byline, "via <host>" footer, and
/// an Open button (`onOpen`). `isLoading` shows the same layout as a placeholder skeleton.
struct LinkPreviewCard: View {
    let model: LinkPreviewCardModel
    let isLoading: Bool
    let onOpen: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            Image(systemName: Self.symbol(model.glyph))
                .foregroundStyle(Self.colour(model.glyph))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Group {
                    if let heading = model.heading {
                        Text(heading).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Text(model.title).font(.headline).lineLimit(2)
                    if let detail = model.detail {
                        Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                    } else if isLoading {
                        // The skeleton's stand-in for a detail line.
                        Text(verbatim: String(repeating: " ", count: 40)).font(.callout)
                    }
                    if let byline = model.byline {
                        Text(byline).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                // Placeholder skeleton while loading; the Open button stays usable.
                .redacted(reason: isLoading ? .placeholder : [])
                HStack(alignment: .firstTextBaseline) {
                    if let footer = model.footer {
                        Text(footer).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                    }
                    Spacer(minLength: Spacing.m)
                    Button("Open", action: onOpen)
                        .controlSize(.small)
                        .accessibilityIdentifier("linkPreview.open")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Spacing.m)
        .frame(width: ContentWidth.linkPreviewCard, alignment: .leading)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: isLoading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.stateDescription ?? String(localized: "Link preview", bundle: .module))
        .accessibilityIdentifier("linkPreview.card")
    }

    static func symbol(_ glyph: LinkPreviewCardModel.Glyph) -> String {
        switch glyph {
        case .issueOpen: "circle.circle"
        case .issueClosed: "checkmark.circle"
        case .pullOpen, .pullClosed, .pullMerged, .pullDraft: "arrow.triangle.pull"
        case .repo: "book.closed"
        case .commit: "smallcircle.filled.circle"
        case .page: "globe"
        }
    }

    /// Status tokens, as GitHub's states read (design system: status colours are never tinted).
    static func colour(_ glyph: LinkPreviewCardModel.Glyph) -> AnyShapeStyle {
        switch glyph {
        case .issueOpen, .pullOpen: AnyShapeStyle(Color.statusSuccess)
        case .issueClosed, .pullMerged: AnyShapeStyle(Color.statusMerged)
        case .pullClosed: AnyShapeStyle(Color.statusError)
        case .pullDraft, .repo, .commit, .page: AnyShapeStyle(.secondary)
        }
    }
}
