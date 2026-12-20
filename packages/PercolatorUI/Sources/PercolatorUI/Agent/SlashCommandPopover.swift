import PercolatorProtocol
import SwiftUI

/// The composer's slash-command list: compact rows (name with the matched characters emphasised, source tag), the
/// highlighted one tinted with the accent colour (as the palette's selection) and scrolled into view, at most `SlashPopoverPlacement.maxVisibleRows` whole rows tall; each
/// command's argument hint and description in a footer for the highlighted one or as each row's subtitle
/// (`SlashDetailPlacement`); at most `ContentWidth.slashPopover` wide. Keys live in
/// `Composer`; the agent surface floats it above the composer (`SlashPopoverLayer`); moving the pointer over a row highlights it, a
/// click picks (as Return does).
struct SlashCommandPopover: View {
    static let cornerRadius: CGFloat = 10
    /// Concentric with the popover's corners, inset by the list's padding.
    static let rowCornerRadius = cornerRadius - Spacing.xs

    let rows: [SlashRow]
    /// The provider's display name, the tag of every non-native row.
    let providerName: String
    /// An index into `rows`, resolved by the caller.
    let highlighted: Int
    let onHover: (SlashRow.ID) -> Void
    let onPick: (SlashRow) -> Void
    /// The room it may take (`SlashPopoverPlacement.maxHeight`): the list shortens to fit beside the footer.
    var maxHeight: CGFloat = .greatestFiniteMagnitude
    var detailPlacement = SlashDetailPlacement.current
    /// The footer's measured height (divider included), 0 without one.
    @State private var footerHeight: CGFloat = 0
    /// Scales with Dynamic Type (the callout name and caption tag fit at every size).
    @ScaledMetric(relativeTo: .callout) private var rowHeight = SlashPopoverPlacement.rowHeight
    /// Where the pointer last moved over a row (global): a row scrolled under a resting pointer reports the same point,
    /// which must not take the highlight from the keyboard.
    @State private var lastPointer: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let current = rows.indices.contains(highlighted) ? rows[highlighted] : nil
        let footer = detailPlacement == .footer ? current.flatMap(SlashDetailFooter.init(row:)) : nil
        // The footer's room is kept while any row has one, so moving the highlight never resizes the popover: the
        // popover is bottom-anchored, and a footer coming or going would move the rows under the pointer.
        let reservesFooter = detailPlacement == .footer && rows.contains { $0.detailText != nil }
        // Up to `maxVisibleRows`, fewer (one at least) when `maxHeight` less the footer leaves less room.
        let listHeight = SlashPopoverPlacement.listHeight(
            rowCount: rows.count, rowHeight: rowHeight, padding: Spacing.xs, available: maxHeight - footerHeight)
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView { rowStack }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: listHeight)
                    .onChange(of: highlighted) { _, new in
                        guard rows.indices.contains(new) else { return }
                        // No anchor: scrolls only as far as needed to bring the row into view.
                        proxy.scrollTo(rows[new].id)
                    }
            }
            if reservesFooter {
                VStack(alignment: .leading, spacing: 0) {
                    Divider()
                    ZStack(alignment: .topLeading) {
                        SlashDetailFooter.placeholder.hidden().accessibilityHidden(true)
                        if let footer { footer.transition(.opacity) }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
                .onDisappear { footerHeight = 0 }
            }
        }
        .frame(maxWidth: ContentWidth.slashPopover)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: footer != nil)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("slash-popover")
    }

    private var rowStack: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                Button { onPick(row) } label: {
                    SlashCommandRow(
                        row: row, providerName: providerName, isHighlighted: index == highlighted, height: rowHeight,
                        showsSubtitle: detailPlacement == .subtitle)
                }
                .buttonStyle(.plain)
                .onContinuousHover(coordinateSpace: .global) { phase in
                    guard case .active(let location) = phase, location != lastPointer else { return }
                    lastPointer = location
                    onHover(row.id)
                }
                .accessibilityIdentifier("slash-command-\(row.name)")
                .accessibilityValue(Text(verbatim: row.accessibilityValue))
                .accessibilityAddTraits(index == highlighted ? .isSelected : [])
                .id(row.id)
            }
        }
        .padding(Spacing.xs)
    }
}

private struct SlashCommandRow: View {
    let row: SlashRow
    let providerName: String
    let isHighlighted: Bool
    let height: CGFloat
    /// Its hint and description under the name (`SlashDetailPlacement.subtitle`).
    let showsSubtitle: Bool

    var body: some View {
        HStack(spacing: Spacing.m) {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(name).font(.callout.monospaced()).lineLimit(1).truncationMode(.tail)
                if showsSubtitle, let detail = row.detailText {
                    Text(detail.attributed(hintFont: .caption.monospaced()))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: Spacing.m)
            tag
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Spacing.s)
                .padding(.vertical, Spacing.xxs)
                .overlay {
                    Capsule().strokeBorder(.separator)
                }
        }
        .padding(.horizontal, Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .foregroundStyle(.primary)
        .background {
            // The palette's selection tint (`PaletteRowView`), not a solid fill.
            if isHighlighted {
                RoundedRectangle(cornerRadius: SlashCommandPopover.rowCornerRadius).fill(Color.accentColor.opacity(0.2))
            }
        }
        .contentShape(.rect)
    }

    @ViewBuilder private var tag: some View {
        if row.isNative {
            Text("Built in", bundle: .module)
        } else {
            Text(verbatim: providerName)
        }
    }

    /// `/name` with the matched characters bold and accent-coloured.
    private var name: AttributedString {
        let matched = Set(row.matchedOffsets)
        var result = AttributedString("/")
        for (offset, character) in row.name.enumerated() {
            var part = AttributedString(String(character))
            if matched.contains(offset) {
                part.inlinePresentationIntent = .stronglyEmphasized
                part.swiftUI.foregroundColor = Color.accentColor
            }
            result.append(part)
        }
        return result
    }
}

/// The highlighted command's argument hint and description (`SlashDetailPlacement.footer`), two lines' room so every
/// footer is as tall; none when the command has neither.
private struct SlashDetailFooter: View {
    let detail: SlashDetailText?

    /// Reserves a footer's height where the highlighted command has none.
    /// Its description is a space, not empty: an empty `Text` reserves no lines, so the placeholder came out shorter than a
    /// described footer, and highlighting a row without one shrank the popover under the pointer (a click then hit the row
    /// above).
    static var placeholder: Self { Self(detail: SlashDetailText(hint: nil, description: " ")) }

    private init(detail: SlashDetailText) {
        self.detail = detail
    }

    init?(row: SlashRow) {
        guard let detail = row.detailText else { return nil }
        self.detail = detail
    }

    var body: some View {
        Text(detail?.attributed(hintFont: .callout.monospaced()) ?? "")
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(2, reservesSpace: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.s)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: detail?.accessibilityLabel ?? ""))
            .accessibilityValue(Text(verbatim: detail?.hint ?? ""))
            .accessibilityIdentifier("slash-detail")
    }
}

extension SlashDetailText {
    /// The hint in `hintFont`, then the description in the surrounding font.
    func attributed(hintFont: Font) -> AttributedString {
        var result = AttributedString()
        if let hint {
            var part = AttributedString(hint)
            part.font = hintFont
            result.append(part)
        }
        if let description {
            if hint != nil { result.append(AttributedString("  ")) }
            result.append(AttributedString(description))
        }
        return result
    }

    /// A hint-only row has no description: its hint is the label then.
    var accessibilityLabel: String { description ?? hint ?? "" }
}

extension View {
    /// A floating sheet's look: regular Liquid Glass on `cornerRadius`, the composer's and the palette's material. No
    /// shadow of its own under the translucent glass (it showed through and darkened the sheet). The glass is a background
    /// leaf: on the content itself it grew the sheet's accessibility frame past its edges.
    func floatingSheet(cornerRadius: CGFloat) -> some View {
        background {
            Color.clear
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius))
                .accessibilityHidden(true)
        }
    }
}

/// What the composer asks its surface to float while the popover shows: the rows and their actions, and the global frames
/// it is placed by (`SlashPopoverPlacement.frame`).
struct SlashPopoverRequest {
    /// The composer's glass capsule.
    let capsule: CGRect
    /// The field (the representable: its visible rect).
    let field: CGRect
    /// The token's `/` (#280): x of the glyph, its line's top and height; `pending` until the field measured it for this
    /// token (nothing drawn meanwhile), `unmeasured` when it couldn't (the field's leading edge, above the capsule).
    var anchor: SlashAnchor = .unmeasured
    let rows: [SlashRow]
    let providerName: String
    let highlighted: Int
    let onHover: (SlashRow.ID) -> Void
    let onPick: (SlashRow) -> Void

    /// The layer draws the popover (its anchor is known); the request itself (rows, keys) stands regardless.
    var isDrawn: Bool { anchor != .pending }
}

/// The composer's popover request (`Composer` sets it on its capsule; `SlashPopoverLayer` reads it).
struct SlashPopoverRequestKey: PreferenceKey {
    static var defaultValue: SlashPopoverRequest? { nil }

    static func reduce(value: inout SlashPopoverRequest?, nextValue: () -> SlashPopoverRequest?) {
        value = nextValue() ?? value
    }
}

/// Floats the composer's popover over the agent surface from a full-size layer (an overlay of the whole surface), so its
/// layout, drawing, hit testing and accessibility frames are one and the same, where `SlashPopoverPlacement.frame` puts it:
/// its rows' `/` over the token's, within the capsule's edges, above the capsule or the token's line (below the line when
/// there is no room above), capped to that room. Nothing while the anchor is `pending`. Only the popover takes clicks; the
/// rest of the layer is empty.
struct SlashPopoverLayer: View {
    let request: SlashPopoverRequest?
    /// The popover's frame in the layer, each time it changes (tests).
    var onPopoverFrame: ((CGRect) -> Void)?
    /// The popover's row height (`SlashCommandPopover`'s, scaled alike): the flip decision's preferred height.
    @ScaledMetric(relativeTo: .callout) private var rowHeight = SlashPopoverPlacement.rowHeight

    var body: some View {
        GeometryReader { proxy in
            if let request, request.isDrawn {
                // Every frame global, so they land in this layer's space whatever lies between them.
                let origin = proxy.frame(in: .global).origin
                let local = { (rect: CGRect) in rect.offsetBy(dx: -origin.x, dy: -origin.y) }
                let frame = SlashPopoverPlacement.frame(
                    anchor: request.anchor.rect.map(local), field: local(request.field), capsule: local(request.capsule),
                    layerHeight: proxy.size.height, preferredHeight: SlashPopoverPlacement.preferredHeight(rowHeight: rowHeight))
                let popover = SlashCommandPopover(
                    rows: request.rows, providerName: request.providerName, highlighted: request.highlighted,
                    onHover: request.onHover, onPick: request.onPick, maxHeight: frame.maxHeight
                )
                .floatingSheet(cornerRadius: SlashCommandPopover.cornerRadius)
                .frame(width: frame.width, alignment: .leading)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { onPopoverFrame?($0) }
                VStack(alignment: .leading, spacing: 0) {
                    switch frame.edge {
                    case .above:
                        Spacer(minLength: 0)
                        popover
                        Color.clear
                            .frame(height: max(0, proxy.size.height - frame.inset))
                            .allowsHitTesting(false)
                    case .below:
                        Color.clear.frame(height: frame.inset).allowsHitTesting(false)
                        popover
                        Spacer(minLength: 0)
                    }
                }
                .padding(.leading, max(0, frame.leading))
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .transition(.opacity)
            }
        }
        .coordinateSpace(.named(Self.space))
    }

    private nonisolated static let space = "slash-popover-layer"
}
