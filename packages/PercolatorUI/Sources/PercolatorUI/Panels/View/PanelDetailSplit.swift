import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A list or board and its selected row's or card's detail (spec "Detail"), placed by `PanelDetailPlacement`. The content
/// keeps its identity as a detail comes and goes beside or below it, so it stays scrolled where it was; pushed, the detail
/// takes its place (a hidden iOS List keeps its cells in the accessibility tree) and the content is rebuilt on Back.
/// Its Close button (beside or below) and Esc close it (#1660), asking first when its form holds typed values.
struct PanelDetailSplit<Content: View>: View {
    let placement: PanelDetailPlacement
    /// The row or card whose detail shows; nil = the content alone.
    let shown: PanelShownItem?
    let runner: PanelActionRunner
    /// The least width the content keeps beside a detail.
    var contentMinWidth: CGFloat?
    /// The detail's width beside the content; nil = it shares the room evenly.
    var detailWidth: CGFloat?
    /// Clears the selection: Back, Close or Esc.
    let dismiss: () -> Void
    @ViewBuilder let content: Content
    /// The close waiting for the person's word on the form's typed values.
    @State private var discarding: Discarding?

    private struct Discarding {
        let id: String
        let form: PanelForm
    }

    private var beside: Bool { placement == .beside }

    var body: some View {
        split
            .onKeyPress(.escape) {
                guard let shown, runner.model.escapeClosesDetail(of: shown.id) else { return .ignored }
                close(shown.id)
                return .handled
            }
            .confirmationDialog(
                String(localized: "Discard what you typed?", bundle: #bundle),
                isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
                titleVisibility: .visible, presenting: discarding
            ) { asked in
                Button(String(localized: "Discard", bundle: #bundle), role: .destructive) {
                    runner.model.cancel(asked.form)
                    // Another item may be selected by now.
                    if shown?.id == asked.id { dismiss() }
                }
                Button(String(localized: "Keep Editing", bundle: #bundle), role: .cancel) {}
            }
    }

    private func close(_ id: String) {
        switch runner.model.detailClosing(of: id) {
        case .now: dismiss()
        case .asks(let form): discarding = Discarding(id: id, form: form)
        case .waits: break
        }
    }

    @ViewBuilder private var split: some View {
        if placement == .pushed, let shown {
            PanelPushedDetail(title: shown.title, back: dismiss) { PanelItemDetail(id: shown.id, runner: runner).id(shown.id) }
                .transition(.move(edge: .trailing))
        } else {
            let layout = placement == .below ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                content
                    .frame(minWidth: beside && shown != nil ? contentMinWidth : nil, maxWidth: .infinity, maxHeight: .infinity)
                if let shown {
                    Rectangle().fill(.separator)
                        .frame(width: beside ? 1 : nil, height: beside ? nil : 1)
                        .accessibilityHidden(true)
                    PanelItemDetail(id: shown.id, runner: runner, close: { close(shown.id) })
                        .id(shown.id)
                        .frame(width: beside ? detailWidth : nil)
                        .frame(maxWidth: beside && detailWidth != nil ? nil : .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

/// The row or card whose detail shows.
struct PanelShownItem: Equatable {
    let id: String
    let title: String
}

/// A row's or card's detail as the model has it (`PanelTabModel.shownDetail`): the program's node, a spinner, or why it
/// didn't load with Retry. Hosts give it the id as identity: the next item's never opens scrolled or focused as the last.
struct PanelItemDetail: View {
    let id: String
    let runner: PanelActionRunner
    /// nil = no Close button (pushed: Back).
    var close: (() -> Void)?

    var body: some View {
        if case .node(let node)? = runner.model.shownDetail(of: id) {
            PanelDetailNode(node: node, owner: id, runner: runner, close: close)
        } else {
            VStack(spacing: 0) {
                if let close {
                    HStack {
                        Spacer(minLength: 0)
                        PanelDetailCloseButton(close: close)
                    }
                }
                unloaded.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder private var unloaded: some View {
        switch runner.model.shownDetail(of: id) {
        case .failed(let message)?:
            PanelErrorContent(title: String(localized: "Couldn't load the detail", bundle: #bundle), message: message) {
                runner.model.retryDetail(row: id)
            }
        default:
            PanelLoadingContent()
        }
    }
}

/// A detail in place of its list or board (#1422, `PanelDetailPlacement.pushed`): a back bar naming the row or card, then
/// the detail. Back clears the selection.
struct PanelPushedDetail<Detail: View>: View {
    let title: String
    let back: () -> Void
    @ViewBuilder let detail: Detail
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                Button(action: back) {
                    Label(String(localized: "Back", bundle: #bundle), systemImage: "chevron.backward")
                        .frame(minHeight: geometry.minHitTarget)
                        .contentShape(.rect)
                }
                .accessibilityIdentifier("panel-detail-back")
                Text(title).font(.headline).lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, geometry.toolbarPadding)
            Divider()
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
