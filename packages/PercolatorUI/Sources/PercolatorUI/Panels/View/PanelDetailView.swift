import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A row's detail or a body detail: one of detail, form, empty, loading or error (spec "Detail").
struct PanelDetailNode: View {
    let node: PanelNode
    /// The row or card whose detail this is; nil = the body.
    var owner: String?
    let runner: PanelActionRunner
    /// The Markdown link under the pointer, for the bubble at the detail's bottom.
    @State private var hover = LinkHoverDestination()

    var body: some View {
        switch node {
        case .detail(let detail):
            ScrollView {
                PanelDetailContent(detail: detail, owner: owner, runner: runner, summary: false)
                    .frame(maxWidth: ContentWidth.statePanel * 2, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier(PanelIDs.detail)
            .environment(\.linkHoverDestination, hover)
            .overlay { LinkHoverBubbleLayer(hover: hover) }
        case .form(let form): PanelFormView(form: form, runner: runner)
        case .empty, .loading, .error: PanelStateView(node: node, owner: owner, runner: runner)
        case .list, .grid, .board, .unknown: PanelUnknownPlaceholder()
        }
    }
}

/// A centred spinner (a lazy detail being fetched).
struct PanelLoadingContent: View {
    var body: some View {
        DelayedProgressView()
            .emptyStateFill()
            .accessibilityIdentifier(PanelIDs.loading)
    }
}

/// A detail's content: title, subtitle, label/value fields, a paragraph (plain, Markdown, or monospaced scrolling
/// sideways on a fill), actions wrapping onto lines. `summary` (a list header): no paragraph.
struct PanelDetailContent: View {
    let detail: PanelDetail
    var owner: String?
    let runner: PanelActionRunner
    let summary: Bool
    @Environment(\.panelGeometry) private var geometry
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if let title = detail.title { Text(title).font(.title3).textSelection(.enabled) }
            if let subtitle = detail.subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
            if let fields = detail.fields, !fields.isEmpty { fieldGrid(fields) }
            if !summary, let text = detail.text, !text.isEmpty { paragraph(text) }
            if let actions = detail.actions, !actions.isEmpty {
                PanelWrap(spacing: Spacing.m) {
                    ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                        let id = PanelIDs.detailAction(index, summary: summary)
                        PanelActionButton(action: action, id: id, key: PanelIDs.actKey(id, owner: owner),
                                          rows: PanelListRules.detailActionRows(selection: runner.model.selection, summary: summary),
                                          runner: runner)
                    }
                }
            }
        }
        .padding(summary ? 0 : geometry.detailPadding)
    }

    /// iPhone (spec "Detail"): each label above its value.
    private var stacksFields: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    @ViewBuilder private func fieldGrid(_ fields: [PanelField]) -> some View {
        if stacksFields {
            VStack(alignment: .leading, spacing: Spacing.s) {
                ForEach(Array(fields.enumerated()), id: \.offset) { index, field in
                    VStack(alignment: .leading, spacing: Spacing.xxs) {
                        Text(field.label).font(.subheadline).foregroundStyle(.secondary)
                        value(field)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(PanelIDs.detailField(index, summary: summary))
                }
            }
        } else {
            grid(fields)
        }
    }

    private func grid(_ fields: [PanelField]) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Spacing.l, verticalSpacing: Spacing.xs) {
            ForEach(Array(fields.enumerated()), id: \.offset) { index, field in
                GridRow {
                    Text(field.label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    value(field)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(PanelIDs.detailField(index, summary: summary))
            }
        }
    }

    @ViewBuilder private func value(_ field: PanelField) -> some View {
        let text = field.format == .date ? PanelText.absolute(field.value) : field.value
        Text(text)
            .font(field.monospaced == true ? .body.monospaced() : .body)
            .foregroundStyle(field.role.map { AnyShapeStyle(PanelTint.colors(role: $0, tint: nil).text) } ?? AnyShapeStyle(.primary))
            .textSelection(.enabled)
    }

    @ViewBuilder private func paragraph(_ text: String) -> some View {
        if detail.markdown == true {
            // Raw HTML stays text and images stay links (ADR 0007). A link opens through the daemon, never the system.
            PanelMarkdown(text: text)
                .environment(\.openURL, OpenURLAction { url in
                    runner.openLink(url)
                    return .handled
                })
        } else if detail.monospaced == true {
            ScrollView(.horizontal) {
                Text(text).font(.body.monospaced()).fixedSize().textSelection(.enabled).padding(Spacing.m)
            }
            .background(.quinary, in: RoundedRectangle(cornerRadius: geometry.cardCornerRadius))
        } else {
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Lays children out in lines, wrapping when the next doesn't fit (detail actions). Only a child wider
/// than a whole line shrinks to it.
struct PanelWrap: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = lines(subviews, width: proposal.width ?? .infinity)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in line.indices {
                let size = Self.size(subviews[index], width: bounds.width)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }

    private static func size(_ subview: LayoutSubview, width: CGFloat) -> CGSize {
        let ideal = subview.sizeThatFits(.unspecified)
        return ideal.width <= width ? ideal : subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    private struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func lines(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var lines: [Line] = []
        var current = Line()
        for index in subviews.indices {
            let size = Self.size(subviews[index], width: width)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                lines.append(current)
                current = Line()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { lines.append(current) }
        return lines
    }
}
