import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A row's detail or a body detail: one of detail, form, empty, loading or error (spec "Detail").
struct PanelDetailNode: View {
    let node: PanelNode
    /// The row or card whose detail this is; nil = the body.
    var owner: String?
    let runner: PanelActionRunner
    /// Its bar's window controls; nil = the body, or a sheet.
    var controls: PanelDetailControls?
    /// false = a sheet: its toolbar holds the actions.
    var showsBar = true

    var body: some View {
        if case .detail(let detail) = node {
            PanelDetailPage(detail: detail, owner: owner, runner: runner, controls: controls, showsBar: showsBar)
        } else if let controls {
            VStack(spacing: 0) {
                PanelDetailBarRow(controls: controls, closeDisabled: isSubmitting)
                other.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            other
        }
    }

    private var isSubmitting: Bool {
        if case .form(let form) = node { runner.model.isSubmitting(form) } else { false }
    }

    @ViewBuilder private var other: some View {
        switch node {
        case .detail: EmptyView()
        case .form(let form): PanelFormView(form: form, runner: runner, inDetail: owner != nil)
        case .empty, .loading, .error: PanelStateView(node: node, owner: owner, runner: runner)
        case .list, .table, .grid, .board, .unknown: PanelUnknownPlaceholder()
        }
    }
}

/// A detail filling its pane (#1587): everything scrolls under its glass bar, whose line the title shares while there is
/// room for both.
struct PanelDetailPage: View {
    let detail: PanelDetail
    var owner: String?
    let runner: PanelActionRunner
    var controls: PanelDetailControls?
    var showsBar = true
    /// The Markdown link under the pointer, for the bubble at the detail's bottom.
    @State private var hover = LinkHoverDestination()
    /// What the bar leaves the title. Never the detail's width (#1676): each step of a resize would build the detail again.
    @State private var room = PanelTitleRoom()
    @State private var bar: CGSize = .zero
    @Environment(\.panelGeometry) private var geometry

    private nonisolated static let columnWidth = ContentWidth.statePanel * 2

    private var hasBar: Bool { showsBar && (controls != nil || detail.actions?.isEmpty == false) }

    var body: some View {
        let shares = hasBar && detail.title != nil && room.shares
        ScrollView {
            PanelDetailContent(
                detail: detail, owner: owner, runner: runner, summary: false,
                headerRoom: shares ? CGSize(width: room.taken, height: bar.height - geometry.detailPadding) : .zero)
                .padding([.horizontal, .bottom], geometry.detailPadding)
                .padding(.top, hasBar && !shares ? bar.height : geometry.detailPadding)
                // `.top`: text can measure a line taller than it draws, and centred content would start lower.
                .frame(maxWidth: Self.columnWidth, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .overlay(alignment: .topTrailing) {
            if hasBar {
                PanelDetailBarLayer(actions: detail.actions ?? [], owner: owner, runner: runner, controls: controls) { bar = $0 }
            }
        }
        .onGeometryChange(for: PanelTitleRoom.self) { [bar] in
            PanelTitleRoom(width: $0.size.width, bar: bar.width, column: Self.columnWidth)
        } action: { room = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(PanelIDs.detail)
        .environment(\.linkHoverDestination, hover)
        .overlay { LinkHoverBubbleLayer(hover: hover) }
    }
}

/// A detail's bar over its top trailing corner. It knows the detail's width down to a whole step: each step of a resize would
/// build the bar again (#1676).
private struct PanelDetailBarLayer: View {
    let actions: [PanelAction]
    let owner: String?
    let runner: PanelActionRunner
    let controls: PanelDetailControls?
    let sized: (CGSize) -> Void
    @State private var width: CGFloat = 0

    /// A divisor of the widths where `PanelDetailBar.maxIcons` changes.
    private nonisolated static let step: CGFloat = 20

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onGeometryChange(for: CGFloat.self) { ($0.size.width / Self.step).rounded(.down) * Self.step } action: { width = $0 }
            .overlay(alignment: .topTrailing) {
                PanelDetailBarView(actions: actions, owner: owner, runner: runner, controls: controls, width: width)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { sized($0) }
            }
    }
}

/// Whether a detail's title sits on its bar's line, and what the bar takes of the text's column there: less in a pane wider
/// than the column.
private struct PanelTitleRoom: Equatable {
    var shares = false
    var taken: CGFloat = 0

    init() {}

    nonisolated init(width: CGFloat, bar: CGFloat, column: CGFloat) {
        shares = PanelDetailBar.sharesLine(width: width, bar: bar)
        taken = max(0, bar - max(0, width - column))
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

/// A detail's content: title, subtitle, label/value fields, a paragraph and sections of entries. Its actions are in its bar.
struct PanelDetailContent: View {
    let detail: PanelDetail
    var owner: String?
    let runner: PanelActionRunner
    /// A list header's strip: everything but the paragraph and sections, with its actions last.
    let summary: Bool
    /// What the bar takes of the title's line: trailing room, and the least height before the fields.
    var headerRoom: CGSize = .zero
    @Environment(\.panelGeometry) private var geometry
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if detail.title != nil || detail.subtitle != nil {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    if let title = detail.title { Text(title).font(.title3).textSelection(.enabled) }
                    if let subtitle = detail.subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                }
                .padding(.trailing, headerRoom.width)
                .frame(minHeight: max(0, headerRoom.height), alignment: .topLeading)
            }
            if let fields = detail.fields, !fields.isEmpty { fieldGrid(fields) }
            if summary {
                actionButtons
            } else {
                if let text = detail.text, !text.isEmpty {
                    PanelParagraph(text: text, markdown: detail.markdown == true, monospaced: detail.monospaced == true, runner: runner)
                }
                ForEach(detail.sections ?? []) { PanelDetailSectionView(section: $0, runner: runner) }
            }
        }
    }

    @ViewBuilder private var actionButtons: some View {
        if let actions = detail.actions, !actions.isEmpty {
            PanelWrap(spacing: Spacing.m) {
                ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                    let id = PanelIDs.detailAction(index, summary: true)
                    PanelActionButton(action: action, id: id, key: PanelIDs.actKey(id, owner: owner),
                                      rows: PanelListRules.detailActionRows(selection: runner.model.selection, summary: true),
                                      runner: runner)
                }
            }
        }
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
