import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A detail's glass bar (#1587, spec "Detail"), over its top trailing corner: its actions by `PanelDetailBar`, then the
/// window controls. The detail's text scrolls under it.
struct PanelDetailBarView: View {
    let actions: [PanelAction]
    /// The row or card whose detail this is; nil = the body.
    let owner: String?
    let runner: PanelActionRunner
    let controls: PanelDetailControls?
    /// The detail's width.
    let width: CGFloat
    @Environment(\.panelGeometry) private var geometry

    /// What the other controls leave of the detail's width.
    private func titledWidth(_ layout: PanelDetailBar) -> CGFloat {
        let others = layout.icons.count + (layout.menu.isEmpty ? 0 : 1) + (controls == nil ? 0 : controls?.expanded == nil ? 1 : 2)
        let spacing = 2 * Spacing.m + Spacing.s + 4 * Spacing.xxs + ScrollBarRoom.width
        return PanelDetailBar.titledWidth(width: width, others: CGFloat(others) * PanelBarControl.side(geometry), spacing: spacing)
    }

    var body: some View {
        let layout = PanelDetailBar.layout(actions, width: width)
        GlassEffectContainer(spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                if !actions.isEmpty {
                    PanelBarCapsule {
                        if let titled = layout.titled {
                            PanelCappedWidth(maxWidth: titledWidth(layout)) {
                                PanelDetailActionButton(action: actions[titled], index: titled, owner: owner, runner: runner, inBar: true)
                            }
                        }
                        ForEach(layout.icons, id: \.self) { index in
                            PanelDetailActionButton(action: actions[index], index: index, owner: owner, runner: runner, iconOnly: true, inBar: true)
                        }
                        if !layout.menu.isEmpty {
                            PanelDetailActionMenu(actions: actions, indices: layout.menu, owner: owner, runner: runner, inBar: true)
                        }
                    }
                }
                if let controls { PanelDetailControlsView(controls: controls) }
            }
        }
        .padding(Spacing.m)
        // Beside an always-visible scroll bar, not over it.
        .padding(.trailing, ScrollBarRoom.width)
    }
}

/// The bar of a detail without actions (loading, failed, a form): the window controls on a row of their own.
struct PanelDetailBarRow: View {
    let controls: PanelDetailControls
    var closeDisabled = false

    var body: some View {
        PanelDetailControlsView(controls: controls, closeDisabled: closeDisabled)
            .padding([.top, .horizontal], Spacing.m)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// Expand (a wide board's card) and Close.
private struct PanelDetailControlsView: View {
    let controls: PanelDetailControls
    var closeDisabled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PanelBarCapsule {
            if let expanded = controls.expanded {
                let title = expanded.wrappedValue
                    ? String(localized: "Shrink", bundle: #bundle) : String(localized: "Expand", bundle: #bundle)
                button(expanded.wrappedValue ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       title: title, id: PanelIDs.expandDetail) {
                    withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { expanded.wrappedValue.toggle() }
                }
            }
            button("xmark", title: PanelText.closeDetail, id: PanelIDs.closeDetail, action: controls.close)
                .disabled(closeDisabled)
        }
    }

    private func button(_ symbol: String, title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(BarSymbol.font).modifier(PanelBarControl())
        }
        .buttonStyle(.plain)
        .modifier(PanelBarHover())
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}

/// One glass capsule of bar controls.
private struct PanelBarCapsule<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.panelPicture) private var picture

    var body: some View {
        let bar = HStack(spacing: 0) { content }.padding(Spacing.xxs)
        if picture {
            bar.background(.quaternary, in: .capsule).fixedSize()
        } else {
            bar.glassEffect(.regular.interactive(), in: .capsule).fixedSize()
        }
    }
}

extension EnvironmentValues {
    /// The panel is drawn for a picture (`PanelPictureRenderer`): a capture leaves glass out.
    @Entry var panelPicture = false
}

/// A bar control's room and hit area.
struct PanelBarControl: ViewModifier {
    @Environment(\.panelGeometry) private var geometry

    static func side(_ geometry: PanelGeometry) -> CGFloat { max(geometry.minHitTarget, BaseTokens.markSlot + Spacing.m) }

    func body(content: Content) -> some View {
        let side = Self.side(geometry)
        content.frame(minWidth: side, minHeight: side).contentShape(.rect)
    }
}

/// A bar control lights up under the pointer, as the system's toolbar buttons do: interactive glass alone doesn't on the Mac.
/// Goes outside the button, so a menu's shows too.
struct PanelBarHover: ViewModifier {
    /// It has a fill of its own, which hides what is behind it.
    var filled = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        #if os(macOS)
        let lit = hovering && isEnabled
        content
            .background(lit && !filled ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .capsule)
            .brightness(lit && filled ? 0.08 : 0)
            .onHover { hovering = $0 }
        #else
        content
        #endif
    }
}

/// One of a detail's actions as a button: in its bar, or in a sheet's toolbar.
struct PanelDetailActionButton: View {
    let action: PanelAction
    let index: Int
    let owner: String?
    let runner: PanelActionRunner
    var iconOnly = false
    var inBar = false

    var body: some View {
        let id = PanelIDs.detailAction(index)
        PanelActionButton(
            action: action, id: id, key: PanelIDs.actKey(id, owner: owner),
            rows: PanelListRules.detailActionRows(selection: runner.model.selection, summary: false),
            iconOnly: iconOnly, inBar: inBar, runner: runner)
    }
}

/// The actions that don't show in the bar, under ⋯; it shows their progress and failures.
struct PanelDetailActionMenu: View {
    let actions: [PanelAction]
    let indices: [Int]
    let owner: String?
    let runner: PanelActionRunner
    var inBar = false

    private func key(_ index: Int) -> String { PanelIDs.actKey(PanelIDs.detailAction(index), owner: owner) }

    var body: some View {
        let model = runner.model
        let failure = indices.lazy.compactMap { index in
            model.actFailure(key(index)).map { PanelText.actFailed(actions[index].title, $0) }
        }.first
        let menu = Menu {
            ForEach(indices, id: \.self) { index in
                let action = actions[index]
                Button(role: action.style == .destructive ? .destructive : nil) {
                    runner.perform(action, id: key(index),
                                   rows: PanelListRules.detailActionRows(selection: model.selection, summary: false))
                } label: {
                    if let symbol = action.symbol { Label(action.title, systemImage: symbol) } else { Text(action.title) }
                }
                .disabled(action.disabled == true || model.isBusy(key(index)))
            }
        } label: {
            Group {
                if indices.contains(where: { model.isBusy(key($0)) }) {
                    ProgressView().controlSize(.small)
                } else if failure != nil {
                    PanelActFailureMark()
                } else {
                    Image(systemName: "ellipsis").font(BarSymbol.font)
                }
            }
            .modifier(PanelBarControl())
        }
        .menuIndicator(.hidden)
        .help(failure ?? String(localized: "More", bundle: #bundle))
        .accessibilityLabel(String(localized: "More", bundle: #bundle))
        .accessibilityValue(failure ?? "")
        .accessibilityIdentifier(PanelIDs.moreDetail)
        if inBar {
            menu.menuStyle(.button).buttonStyle(.plain).fixedSize().modifier(PanelBarHover())
        } else {
            menu
        }
    }
}
