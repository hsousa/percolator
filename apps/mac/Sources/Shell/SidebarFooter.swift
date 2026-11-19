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
    static func showsQueue(_ snapshot: SlotSnapshot) -> Bool { BuildQueueCard.isVisible(snapshot) }
    /// A host's queue model/view is keyed by its queue, so a host switch never reuses the previous host's.
    static func queueIdentity(_ slots: SlotQueue) -> ObjectIdentifier { ObjectIdentifier(slots) }
    /// The scroll area exists only while at least one card has something to show.
    static func showsScroll(rows: [FooterAccountRow], snapshot: SlotSnapshot) -> Bool {
        showsProviders(rows: rows) || showsQueue(snapshot)
    }
    /// A remote that isn't connected shows only the host row.
    static func showsCards(replacesContent: Bool) -> Bool { !replacesContent }
}

/// The sidebar's pinned footer (`sidebar-footer`): the host row, then the providers and build queue cards in a scroll
/// area capped at `SidebarFooterMetrics.maxFraction` of the sidebar, over a material backing.
struct SidebarFooter: View {
    let scene: SceneModel
    let host: HostScope
    let sidebarHeight: CGFloat
    /// Called with the scroll area's height whenever it changes (0 without cards).
    var onHeightChange: (CGFloat) -> Void = { _ in }
    @State private var contentHeight: CGFloat = 0
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let cards = SidebarFooterModel.showsCards(replacesContent: HostStateModel(host.connection).replacesContent)
        let rows = SidebarFooterModel.rows(
            accounts: host.store.accounts, usage: host.store.usage, providers: host.store.providers, now: Date()
        )
        let scrolls = cards && SidebarFooterModel.showsScroll(rows: rows, snapshot: host.slots.snapshot)
        let height = scrolls ? SidebarFooterMetrics.height(content: contentHeight, sidebar: sidebarHeight) : 0
        VStack(spacing: 0) {
            Divider()
            HostFooterRow(scene: scene)
            if scrolls {
                ScrollView {
                    VStack(spacing: 0) {
                        FooterProvidersCard(store: host.store)
                        FooterBuildQueue(
                            host: host, scene: scene, topSpacing: rows.isEmpty ? 0 : Spacing.s,
                            onOpenSettings: {
                                app.settingsHost = host.ref
                                app.settingsTab = .buildQueue
                                openSettings()
                            }
                        )
                            .id(SidebarFooterModel.queueIdentity(host.slots))
                    }
                    .padding(.horizontal, Spacing.m)
                    .padding(.bottom, Spacing.m)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured in
                        // The first measurement (from 0) sets the height without animating.
                        if contentHeight > 0 {
                            withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { contentHeight = measured }
                        } else {
                            contentHeight = measured
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: height)
            }
        }
        // Material backing (the top `Divider` is its hairline): the list is inset by the footer's height
        // (`safeAreaInset`), so rows scrolling under it are blurred instead of showing through (#597).
        .background(.bar)
        .onChange(of: height) { onHeightChange(height) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar-footer")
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
