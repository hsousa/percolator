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

/// What the composer asks its surface to float while the popover shows: the rows and their actions, and the composer's
/// glass capsule (global frame) it floats above.
struct SlashPopoverRequest {
    let capsule: CGRect
    /// Global x of the field's leading edge.
    let fieldMinX: CGFloat
    let rows: [SlashRow]
    let providerName: String
    let highlighted: Int
    let onHover: (SlashRow.ID) -> Void
    let onPick: (SlashRow) -> Void
}

/// The composer's popover request (`Composer` sets it on its capsule; `SlashPopoverLayer` reads it).
struct SlashPopoverRequestKey: PreferenceKey {
    static var defaultValue: SlashPopoverRequest? { nil }

    static func reduce(value: inout SlashPopoverRequest?, nextValue: () -> SlashPopoverRequest?) {
        value = nextValue() ?? value
    }
}

/// Floats the composer's popover over the agent surface from a full-size layer (an overlay of the whole surface), so its
/// layout, drawing, hit testing and accessibility frames are one and the same: bottom `SlashPopoverPlacement.gap` above
/// the capsule, its rows' text in line with the field's (`textInset` left of the field's edge), no wider than the
/// capsule, capped to the room above it. Only the popover takes clicks; the rest of the layer is empty.
struct SlashPopoverLayer: View {
    let request: SlashPopoverRequest?

    var body: some View {
        GeometryReader { proxy in
            if let request {
                // Both frames global, so the capsule lands in this layer's space whatever lies between them.
                let origin = proxy.frame(in: .global).origin
                let capsule = request.capsule.offsetBy(dx: -origin.x, dy: -origin.y)
                let leading = max(0, request.fieldMinX - origin.x - SlashPopoverPlacement.textInset)
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 0)
                    SlashCommandPopover(
                        rows: request.rows, providerName: request.providerName, highlighted: request.highlighted,
                        onHover: request.onHover, onPick: request.onPick,
                        maxHeight: SlashPopoverPlacement.maxHeight(capsuleTop: capsule.minY)
                    )
                    .floatingSheet(cornerRadius: SlashCommandPopover.cornerRadius)
                    .frame(width: max(0, capsule.maxX - leading), alignment: .leading)
                    Color.clear
                        .frame(height: max(0, proxy.size.height - capsule.minY + SlashPopoverPlacement.gap))
                        .allowsHitTesting(false)
                }
                .padding(.leading, leading)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .transition(.opacity)
            }
        }
    }
}
