import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A custom group's header row (#304, #894): a quiet small-caps label, no glyph and no background at rest. On hover a
/// chevron follows the name and a trailing "＋" menu shows; a click anywhere on the name toggles
/// collapse. While collapsed with something waiting (`GroupHeader.attentionCount`), an orange number badge sits in the
/// trailing slot (none while expanded). Its own view: the hover state re-runs only this row.
///
/// A project dragged onto it is appended to the group (the drop itself is the List's one drop destination in
/// `SidebarView`, which sets `targeted` from the hovered row); the header is outlined while targeted (by
/// `SidebarDragFeedback`, at `outlineRect`), and a collapsed group springs open after `springDelay` of it.
struct SidebarGroupHeader<MenuContent: View, DragSource: ViewModifier>: View {
    let header: SidebarModel.GroupHeader
    /// The row's drag source, applied again inside the name's Button: a plain Button takes the mouse-down, so the row's
    /// own `.draggable` (outside it) never starts a drag from the name (VM-traced, macOS 27).
    let dragSource: DragSource
    /// A project drag hovers it and would join the group.
    let targeted: Bool
    let toggle: () -> Void
    let springOpen: () -> Void
    @ViewBuilder let menu: () -> MenuContent

    @State private var hovering = false
    @State private var spring: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How far the drop target's "append" outline reaches past the header row's frame on each side (#304): the glyph
    /// sits at the row's leading edge and the "＋"/badge at its trailing edge, so both stay inside it.
    static var outlineOutset: CGFloat { 5 }
    /// The outline's inset from the row's top and bottom (22pt tall): clear of a group ring squeezed between stacked
    /// headers (`SidebarDrop.highlightBox`).
    static var outlineVerticalInset: CGFloat { 2 }

    /// The drop target's outline around the header row's frame `content` (pure: `SidebarDropTests` checks it clears
    /// the glyph and stays inside the group ring).
    static func outlineRect(content: CGRect) -> CGRect {
        content.insetBy(dx: -outlineOutset, dy: outlineVerticalInset)
    }

    /// How long a project drag hovers a collapsed header before it opens.
    static var springDelay: Duration { .milliseconds(800) }

    var body: some View {
        HStack(spacing: Spacing.s) {
            Button(action: toggle) {
                HStack(spacing: Spacing.xs) {
                    Text(header.name)
                        .font(.system(size: 11, weight: .semibold).smallCaps())
                        .tracking(0.4)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    chevron
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .modifier(dragSource)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel(header.name)
            .accessibilityValue(header.isCollapsed ? "collapsed" : "expanded")
            .accessibilityIdentifier("group-header-\(header.name)")
            trailing
        }
        .foregroundStyle(.secondary)
        // No leading padding (#589): the label sits at the row's leading edge, in line with a loose project's tile and
        // left of a member's (VM screenshot: a leading padding shows, unlike the row's AX frame suggests).
        .padding(.trailing, SidebarMetrics.headerHorizontalPadding + Spacing.xs)
        .frame(minHeight: 22)
        // The hover wash only: the drop target's "append" outline is drawn by the List-level `SidebarDragFeedback`
        // (`outlineRect`), since a row can't draw past its own edges.
        .background {
            // Reaches past the glyph by the trailing padding, so the wash keeps even room on both sides.
            RoundedRectangle(cornerRadius: 7)
                .fill(hovering ? Color.primary.opacity(0.04) : .clear)
                .padding(.leading, -(SidebarMetrics.headerHorizontalPadding + Spacing.xs))
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { menu() }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: hovering)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: targeted)
        .onChange(of: targeted, initial: true) { if targeted { beginTargeting() } else { endTargeting() } }
        .onDisappear { endTargeting() }
    }

    /// The hover chevron after the label: right while collapsed, down while open.
    @ViewBuilder
    private var chevron: some View {
        if hovering {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .rotationEffect(.degrees(header.isCollapsed ? 0 : 90))
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if hovering {
            Menu {
                menu()
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add a project or group, rename or delete this group")
            .accessibilityIdentifier("group-add-\(header.name)")
        } else if header.isCollapsed, header.attentionCount > 0 {
            Text(header.attentionCount, format: .number)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(minWidth: 17, minHeight: 17)
                .background(Capsule().fill(Color.statusWaiting))
                .help("Sessions in this group are waiting for you")
                .accessibilityLabel("\(header.attentionCount) waiting")
                .accessibilityIdentifier("group-attention-\(header.name)")
        }
    }

    private func beginTargeting() {
        spring?.cancel()
        guard header.isCollapsed else { return }
        spring = Task {
            try? await Task.sleep(for: Self.springDelay)
            guard !Task.isCancelled, targeted else { return }
            springOpen()
        }
    }

    private func endTargeting() {
        spring?.cancel()
        spring = nil
    }
}

/// The sidebar drag's feedback (#304), a pure overlay on the List (never hit-tested, hidden from accessibility, no
/// row's layout changes, clipped to the List): the insertion line in the gap between two rows and a wash with a thin
/// ring over the highlighted group's extent, and the hovered header's 2pt "append" outline. Frames are window
/// (`.global`) frames of the rows' content (`SidebarDragTracking`); `list` is the List's.
struct SidebarDragFeedback: View {
    let indicator: SidebarDrop.Indicator?
    let highlightedGroup: GroupID?
    /// The group header a project drag hovers (it would be appended there).
    let targetGroup: GroupID?
    /// An inset line's leading edge, from its row's content edge.
    let insetLeading: CGFloat
    let frames: [SidebarRowID: CGRect]
    let list: CGRect
    let rows: [SidebarDrop.Slot]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let highlightedGroup,
               let box = SidebarDrop.highlightBox(highlightedGroup, frames: frames, rows: rows, bounds: list) {
                // A wash with a thin ring, padded outside the group's rows but short of its neighbours
                // (`SidebarDrop.highlightBox`); the hovered header's 2pt outline below stays ≥ 3pt inside it.
                RoundedRectangle(cornerRadius: SidebarMetrics.selectionCornerRadius)
                    .fill(Color.accentColor.opacity(0.08))
                    .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
                    .frame(width: box.width, height: box.height)
                    .offset(x: box.minX - list.minX, y: box.minY - list.minY)
                    .transition(.opacity)
            }
            if let targetGroup, let header = frames[.group(targetGroup)] {
                // "Append here": around the header row, ≥ 4pt clear of its glyph and trailing control.
                let outline = SidebarGroupHeader<EmptyView, EmptyModifier>.outlineRect(content: header)
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.accentColor.opacity(0.1))
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .frame(width: outline.width, height: outline.height)
                    .offset(x: outline.minX - list.minX, y: outline.minY - list.minY)
                    .transition(.opacity)
            }
            if let indicator, let y = SidebarDrop.lineY(for: indicator, frames: frames, rows: rows), let frame = frames[indicator.row] {
                // The row's content edges (a selected row's fill): full width spans them, inset starts further in.
                let row = frame.offsetBy(dx: -list.minX, dy: 0)
                let leading = row.minX + (indicator.fullWidth ? 0 : insetLeading)
                SidebarInsertionLine()
                    .frame(width: max(row.maxX - leading, 0))
                    .offset(x: leading, y: y - list.minY - SidebarInsertionLine.height / 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: highlightedGroup)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: targetGroup)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The sidebar drag's insertion line (#304, approved UX frames 2-4): a ring then a 2pt line, as wide as it is laid out
/// (`SidebarDragFeedback` places it: full width = the top level, inset = inside a group or among a project's sessions).
struct SidebarInsertionLine: View {
    static let height: CGFloat = 8

    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .frame(width: 8, height: 8)
            Rectangle()
                .fill(Color.accentColor)
                .frame(height: 2)
        }
        .frame(height: Self.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
