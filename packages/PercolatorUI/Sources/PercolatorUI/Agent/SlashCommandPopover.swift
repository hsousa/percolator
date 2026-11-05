import PercolatorProtocol
import SwiftUI

/// The composer's slash-command list: compact rows (name with the matched characters emphasised, source tag), the
/// highlighted one filled with the accent colour and scrolled into view, at most `SlashPopoverPlacement.maxVisibleRows` tall, then a footer with
/// the highlighted command's `/name hint` and description; at most `ContentWidth.slashPopover` wide. Keys live in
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
    /// The footer's measured height (divider included), 0 without one.
    @State private var footerHeight: CGFloat = 0
    /// Scales with Dynamic Type (the callout name and caption tag fit at every size).
    @ScaledMetric(relativeTo: .callout) private var rowHeight: CGFloat = 24
    /// Where the pointer last moved over a row (global): a row scrolled under a resting pointer reports the same point,
    /// which must not take the highlight from the keyboard.
    @State private var lastPointer: CGPoint?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let current = rows.indices.contains(highlighted) ? rows[highlighted] : nil
        let footer = current.flatMap(SlashDetailFooter.init(row:))
        // The footer's room is kept while any row has one, so moving the highlight never resizes the popover: the
        // popover is bottom-anchored, and a footer coming or going would move the rows under the pointer.
        let reservesFooter = rows.contains { SlashDetailFooter(row: $0) != nil }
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
                    SlashCommandRow(row: row, providerName: providerName, isHighlighted: index == highlighted, height: rowHeight)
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

    var body: some View {
        HStack(spacing: Spacing.m) {
            Text(name).font(.callout.monospaced()).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: Spacing.m)
            tag
                .font(.caption2)
                .foregroundStyle(isHighlighted ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                .padding(.horizontal, Spacing.s)
                .padding(.vertical, Spacing.xxs)
                .overlay {
                    Capsule().strokeBorder(isHighlighted ? AnyShapeStyle(.white.opacity(0.6)) : AnyShapeStyle(.separator))
                }
        }
        .padding(.horizontal, Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .foregroundStyle(isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .background {
            if isHighlighted { RoundedRectangle(cornerRadius: SlashCommandPopover.rowCornerRadius).fill(Color.accentColor) }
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

    /// `/name` with the matched characters bold (and accent-coloured unless the row's fill is the accent).
    private var name: AttributedString {
        let matched = Set(row.matchedOffsets)
        var result = AttributedString("/")
        for (offset, character) in row.name.enumerated() {
            var part = AttributedString(String(character))
            if matched.contains(offset) {
                part.inlinePresentationIntent = .stronglyEmphasized
                if !isHighlighted { part.swiftUI.foregroundColor = Color.accentColor }
            }
            result.append(part)
        }
        return result
    }
}

/// The highlighted command's `/name hint` over its description (two lines' room, so every footer is as tall); none when the
/// command has neither.
private struct SlashDetailFooter: View {
    let name: String
    let hint: String?
    let description: String?

    /// Reserves a footer's height where the highlighted command has none.
    /// Its description is a space, not empty: an empty `Text` reserves no lines, so the placeholder came out shorter than a
    /// described footer, and highlighting a row without one shrank the popover under the pointer (a click then hit the row
    /// above).
    static var placeholder: Self { Self(name: "", hint: nil, description: " ") }

    private init(name: String, hint: String?, description: String?) {
        self.name = name
        self.hint = hint
        self.description = description
    }

    init?(row: SlashRow) {
        let hint = row.argumentHint.flatMap { $0.isEmpty ? nil : $0 }
        let description = row.detail?.description.flatMap { $0.isEmpty ? nil : $0 }
        guard hint != nil || description != nil else { return nil }
        self.name = row.name
        self.hint = hint
        self.description = description
    }

    private var usage: String { hint.map { "/\(name) \($0)" } ?? "/\(name)" }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(verbatim: usage)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            Text(verbatim: description ?? "").font(.callout).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .accessibilityElement(children: .ignore)
        // A hint-only row has no description: its usage is the label then.
        .accessibilityLabel(Text(verbatim: description ?? usage))
        .accessibilityValue(Text(verbatim: hint ?? ""))
        .accessibilityIdentifier("slash-detail")
    }
}

extension View {
    /// A floating sheet's look (Xcode's completion list): solid `.regularMaterial` (not glass), a hairline border and a
    /// soft drop shadow over a tight contact shadow, all on `cornerRadius`; semantic colours, so light and dark both work.
    /// The shadows are drawn by the background shape only: no text shadow, no layout or hit area beyond the sheet.
    func floatingSheet(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        return background {
            shape.fill(.regularMaterial)
                .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        }
        .overlay { shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5).allowsHitTesting(false) }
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
    @ScaledMetric(relativeTo: .callout) private var rowHeight: CGFloat = 24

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
