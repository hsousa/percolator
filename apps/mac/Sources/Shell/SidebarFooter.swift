import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What the footer shows, decided purely.
enum SidebarFooterModel {
    static func rows(
        accounts: [Account], usage: [AccountID: AccountUsage], providers: [ProviderInfo], now: Date
    ) -> [FooterAccountRow] {
        FooterAccounts.rows(
            accounts: accounts, usage: usage, providers: providers, now: now, locale: .current, timeZone: .current
        )
    }

    static func showsProviders(rows: [FooterAccountRow]) -> Bool { !rows.isEmpty }
    /// The one visibility rule for the queue card (`BuildQueueCard` hides itself by it too).
    static func showsQueue(_ snapshot: SlotSnapshot) -> Bool { BuildQueueSummary.isVisible(snapshot) }
    /// A host's queue model/view is keyed by its queue, so a host switch never reuses the previous host's.
    static func queueIdentity(_ slots: SlotQueue) -> ObjectIdentifier { ObjectIdentifier(slots) }
    /// A remote that isn't connected shows no cards.
    static func showsCards(replacesContent: Bool) -> Bool { !replacesContent }
    /// Without a card there is no footer.
    static func isShown(cards: Bool, providers: Bool, queue: Bool) -> Bool { cards && (providers || queue) }
}

/// The sidebar's pinned footer (`sidebar-footer`): the providers card, then the compact build queue card.
/// Only the providers scroll, in what the queue card leaves of `SidebarFooterMetrics.maxFraction` of the sidebar (#1378).
struct SidebarFooter: View {
    /// How far the list runs on under the footer: its gutter and the card's top corners, where rows show around the curve.
    nonisolated static let listOverlap = RegionCard.gutter + RegionCard.cornerRadius

    let scene: SceneModel
    let host: HostScope
    let sidebarHeight: CGFloat
    /// Called with the providers' height whenever it changes by itself (0 without cards). Never for the queue card's lines:
    /// they come and go with every build, and the list would jump to its selection each time (#1378).
    var onHeightChange: (CGFloat) -> Void = { _ in }
    @State private var providersContent: CGFloat = 0
    @State private var queueHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let cards = SidebarFooterModel.showsCards(replacesContent: HostStateModel(host.connection).replacesContent)
        let rows = SidebarFooterModel.rows(
            accounts: host.store.accounts, usage: host.store.usage, providers: host.store.providers, now: Date()
        )
        let queue = SidebarFooterModel.showsQueue(host.slots.shown)
        let providers = SidebarFooterMetrics.providersHeight(
            content: providersContent, queue: queue ? queueHeight : 0, sidebar: sidebarHeight)
        let revealing = cards ? SidebarFooterMetrics.providersHeight(content: providersContent, queue: 0, sidebar: sidebarHeight) : 0
        let shown = SidebarFooterModel.isShown(cards: cards, providers: SidebarFooterModel.showsProviders(rows: rows), queue: queue)
        // Always in the tree, also without a card: the queue view answers a clicked notification (`queueRequest`).
        VStack(spacing: 0) {
            if cards {
                ScrollView {
                    FooterProvidersCard(store: host.store)
                        .padding(.horizontal, Spacing.m)
                        .padding(.top, rows.isEmpty ? 0 : Spacing.m)
                        .padding(.bottom, rows.isEmpty ? 0 : queue ? Spacing.s : Spacing.m)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measure($0, into: $providersContent) }
                }
                .scrollBounceBehavior(.basedOnSize)
                // Content that fits never scrolls, so a resize in flight can't nudge it.
                .scrollDisabled(providersContent <= providers + 1)
                .frame(height: providers)
                FooterBuildQueue(host: host, scene: scene)
                    .id(SidebarFooterModel.queueIdentity(host.slots))
                    .padding(.horizontal, Spacing.m)
                    .padding(.top, queue && rows.isEmpty ? Spacing.m : 0)
                    .padding(.bottom, queue ? Spacing.m : 0)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measure($0, into: $queueHeight) }
            }
        }
        // A card in the chrome's gutters, as a region is (#1501); opaque, so the rows that slide behind its top hide.
        .regionCard()
        .padding(shown ? RegionCard.gutter : 0)
        .opacity(shown ? 1 : 0)
        .windowCorners(leading: true, trailing: false)
        .onChange(of: revealing) { onHeightChange(revealing) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar-footer")
        .accessibilityHidden(!shown)
    }

    /// The first measurement (from 0) sets the height without animating.
    private func measure(_ measured: CGFloat, into height: Binding<CGFloat>) {
        if height.wrappedValue > 0 {
            withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { height.wrappedValue = measured }
        } else {
            height.wrappedValue = measured
        }
    }
}

/// `ProvidersCard` over the host's accounts and usage; re-evaluated every 30 s so reset times and "updated" texts age.
private struct FooterProvidersCard: View {
    let store: DaemonStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let rows = SidebarFooterModel.rows(
                accounts: store.accounts, usage: store.usage, providers: store.providers, now: context.date
            )
            let shows = SidebarFooterModel.showsProviders(rows: rows)
            ZStack {
                if shows { ProvidersCard(rows: rows).transition(.opacity) }
            }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: shows)
            // An account's popover re-reads its usage when it opens (#826); best effort (an older daemon refuses).
            .environment(\.usageRefresh, UsageRefreshAction { [store] key in Task { try? await store.refreshUsage(key) } })
        }
    }
}
