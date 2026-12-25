import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A list or board and its selected row's or card's detail (spec "Detail"), placed by `PanelDetailPlacement`. The content
/// keeps its identity as a detail comes and goes beside or below it, so it stays scrolled where it was; pushed, the detail
/// takes its place (a hidden iOS List keeps its cells in the accessibility tree) and the content is rebuilt on Back.
struct PanelDetailSplit<Content: View, Detail: View>: View {
    let placement: PanelDetailPlacement
    /// The row or card whose detail shows; nil = the content alone.
    let title: String?
    /// The least width the content keeps beside a detail.
    var contentMinWidth: CGFloat?
    /// The detail's width beside the content; nil = it shares the room evenly.
    var detailWidth: CGFloat?
    let back: () -> Void
    @ViewBuilder let content: Content
    @ViewBuilder let detail: Detail

    private var beside: Bool { placement == .beside }

    var body: some View {
        if placement == .pushed, let title {
            PanelPushedDetail(title: title, back: back) { detail }
                .transition(.move(edge: .trailing))
        } else {
            let layout = placement == .below ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                content
                    .frame(minWidth: beside && title != nil ? contentMinWidth : nil, maxWidth: .infinity, maxHeight: .infinity)
                if title != nil {
                    Rectangle().fill(.separator)
                        .frame(width: beside ? 1 : nil, height: beside ? nil : 1)
                        .accessibilityHidden(true)
                    detail
                        .frame(width: beside ? detailWidth : nil)
                        .frame(maxWidth: beside && detailWidth != nil ? nil : .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

/// A row's or card's detail as the model has it (`PanelTabModel.shownDetail`): the program's node, a spinner, or why it
/// didn't load with Retry. Hosts give it the id as identity: the next item's never opens scrolled or focused as the last.
struct PanelItemDetail: View {
    let id: String
    let runner: PanelActionRunner

    var body: some View {
        switch runner.model.shownDetail(of: id) {
        case .node(let node)?:
            PanelDetailNode(node: node, owner: id, runner: runner)
        case .failed(let message)?:
            PanelErrorContent(title: String(localized: "Couldn't load the detail", bundle: #bundle), message: message) {
                runner.model.retryDetail(row: id)
            }
        case .loading?, nil:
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
