import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The detail column (#1513): the window's one place for window, host and session notices, on the chrome above the cards
/// of whatever the window shows. While This Mac's daemon is unreachable the regions' own notices are hidden with it.
struct NoticedDetail<Content: View>: View {
    let scene: SceneModel
    let host: HostScope
    @ViewBuilder let content: Content
    @State private var localUnreachable = false

    var body: some View {
        VStack(spacing: 0) {
            WindowNotices(scene: scene, host: host) { localUnreachable = $0 }
            content.environment(\.hidesHostNotices, localUnreachable && host.ref == .local)
        }
    }
}

/// A leaf, so a drain update or a session's upsert re-runs only it. Features declare their notices here;
/// `NoticeArrangement` decides which shows.
private struct WindowNotices: View {
    let scene: SceneModel
    let host: HostScope
    let onUnreachable: (Bool) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings
    @State private var confirmingReplace = false
    @State private var confirmingStop: DaemonRestartPresentation.Action?
    @State private var atWindowEdge = true

    private var local: DaemonStore { app.local.store }

    private var connection: ConnectionBannerModel {
        ConnectionBannerModel(
            connection: local.connection, mismatch: local.mismatch, awaitingReplace: local.awaitingReplace,
            mismatchPersists: local.mismatchPersists, isReplacing: app.isReplacing,
            isStartingDaemon: app.isStartingDaemon, startFailed: app.startDaemonFailed, launchState: app.launchState,
            canReplace: app.replacer != nil, app: AppVersion.main()
        )
    }

    /// This Mac's daemon doesn't know this app as the person (#561, `Welcome.unverified`); remote hosts never say so.
    private var unverified: Bool {
        guard case .connected = local.connection else { return false }
        return local.isUnverified
    }

    /// The shown session's checkout (#1271: judged on its own workspace); nil while its host shows no content.
    private var trustScope: TrustScope? {
        guard !HostStateModel(host.connection).replacesContent, let session = scene.sessionOnScreen(in: host.store) else { return nil }
        return TrustScope(projectID: session.projectID, sessionID: session.id)
    }

    var body: some View {
        let connection = self.connection
        let restart = DaemonRestartPresentation.pending(local)
        let trust = trustScope
        NoticeStack(
            items(connection: connection, restart: restart, trust: trust),
            surface: .chrome(cornerRadius: RegionCard.cornerRadius), insets: RegionCard.noticeInsets(atWindowEdge: atWindowEdge),
            scope: Scope(host: host.ref, session: trust?.sessionID), onUnreachable: onUnreachable
        )
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: Bool.self) { $0.frame(in: .global).minX < 1 } action: { atWindowEdge = $0 }
        .overlayPreferenceValue(NoticeActionAnchors.self) { DaemonRestartPopoverAnchor(anchor: $0[DaemonRestartPresentation.detailsID]) }
        .overlay(alignment: .top) { trustLoaded(trust) }
        .onChange(of: restart == nil) { _, gone in if gone { scene.showsDaemonRestartPopover = false } }
        .task(id: TrustRefreshKey(trust, in: host.store)) { if let trust { await host.trust.refresh(trust) } }
        // The daemon reads the VM images only when asked: again for each new screen run.
        .task(id: ScreenRunRead(at: local.vmImage?.screenRunAt, seen: app.vmScreenRunNoticeSeen)) {
            guard VMScreenRunNotice.needsRead(local.vmImage, seen: app.vmScreenRunNoticeSeen) else { return }
            // A failure leaves it unread: no notice about something nobody can tell.
            try? await local.refreshVMImage()
        }
        .alert("Replace the daemon?", isPresented: $confirmingReplace) {
            Button("Replace", role: .destructive) { Task { await app.replaceDaemon() } }
                .accessibilityIdentifier("replace-daemon-confirm-replace")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("replace-daemon-confirm-cancel")
        } message: {
            Text(connection.confirmationMessage ?? "")
                .accessibilityIdentifier("replace-daemon-confirm")
        }
        .alert(confirmingStop?.title ?? "", isPresented: Binding(get: { confirmingStop != nil }, set: { if !$0 { confirmingStop = nil } }), presenting: confirmingStop) { action in
            Button(action.title, role: .destructive) { DaemonRestartActions(store: local, scene: scene).perform(action) }
                .accessibilityIdentifier("daemon-restart-confirm-now")
            Button("Keep Waiting", role: .cancel) {}
                .accessibilityIdentifier("daemon-restart-confirm-keep")
        } message: { action in
            Text(action.help ?? "")
        }
        // The restart happened, was cancelled or became a quit: nothing left to confirm.
        .onChange(of: restart?.actions) { _, actions in
            if let action = confirmingStop, actions?.contains(action) != true { confirmingStop = nil }
        }
        .reportsPresentation("daemon-restart-confirm", isPresented: confirmingStop != nil)
        // The daemon connected (replaced elsewhere) or a registration problem took over: nothing left to confirm.
        .onChange(of: connection.action) { _, action in
            if action != .replace, action != .restartNow { confirmingReplace = false }
        }
        .reportsPresentation("replace-daemon-confirm", isPresented: confirmingReplace)
    }

    private struct Scope: Hashable {
        let host: HostRef
        let session: SessionID?
    }

    private struct ScreenRunRead: Equatable {
        let at: Date?
        let seen: Bool
    }

    private func items(connection: ConnectionBannerModel, restart: DaemonRestartPresentation?, trust: TrustScope?) -> [NoticeItem] {
        var items: [NoticeItem] = []
        if let notice = connection.notice { items.append(NoticeItem(notice) { action, _ in perform(action) }) }
        if unverified {
            // Verify Again reconnects: the connector asks the rendezvous for a fresh person ticket.
            items.append(NoticeItem(ConnectionBannerModel.unverified) { _, _ in Task { await local.restart() } })
        }
        if let restart {
            items.append(NoticeItem(restart.notice(host: .local)) { id, _ in
                if id == DaemonRestartPresentation.detailsID {
                    scene.showsDaemonRestartPopover.toggle()
                } else if let action = restart.action(noticeID: id), action.isDestructive {
                    // Always on screen: one click never ends running work.
                    confirmingStop = action
                } else if let action = restart.action(noticeID: id) {
                    DaemonRestartActions(store: local, scene: scene).perform(action)
                }
            })
        }
        if VMScreenRunNotice.shows(local.vmImage, seen: app.vmScreenRunNoticeSeen) {
            items.append(NoticeItem(
                VMScreenRunNotice.notice(host: .local), dismiss: { app.dismissVMScreenRunNotice() },
                perform: { _, _ in app.openVMImageSettings { openSettings() } }))
        }
        return items + hostItems + trustItems(trust)
    }

    /// The shown host's; none while its state replaces its content.
    private var hostItems: [NoticeItem] {
        let state = HostStateModel(host.connection)
        guard !state.replacesContent else { return [] }
        var notices: [Notice] = []
        if let conflict = state.conflictNotice(host: host.ref, device: "Mac") { notices.append(conflict) }
        if let problem = host.store.databaseProblem {
            let presentation = DatabaseProblemPresentation(problem, hostName: host.connection.name)
            let placement = presentation.placement(
                hasProjects: !host.store.projects.isEmpty, hasGroups: !host.store.sidebar.entries.isEmpty)
            if placement == .notice { notices.append(presentation.notice(host: host.ref)) }
        }
        return notices.map { NoticeItem($0) }
    }

    private func trustItems(_ scope: TrustScope?) -> [NoticeItem] {
        guard let scope, let sessionID = scope.sessionID, host.trust.needsReview(scope), let status = host.trust.status(for: scope) else { return [] }
        return [NoticeItem(TrustReviewText.notice(status, host: host.ref)) { _, _ in
            scene.trustReview = SceneModel.TrustReview(status: status, sessionID: sessionID)
        }]
    }

    /// The daemon has answered and there is nothing to review: UI tests wait for this before asserting no notice.
    @ViewBuilder private func trustLoaded(_ scope: TrustScope?) -> some View {
        if let scope, host.trust.status(for: scope) != nil, !host.trust.needsReview(scope) {
            Color.clear.frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityIdentifier("trust-status-loaded")
        }
    }

    private func perform(_ action: String) {
        switch action {
        case ConnectionBannerModel.restartWhenIdleID: Task { await local.requestRestartWhenIdle() }
        // Replace asks first: it stops the daemon's terminals and agents.
        case ConnectionBannerModel.Action.replace.id, ConnectionBannerModel.Action.restartNow.id: confirmingReplace = true
        case ConnectionBannerModel.Action.openSettings.id: app.launcher?.openLoginItemsSettings()
        case ConnectionBannerModel.Action.startDaemon.id: Task { await app.startDaemon() }
        default: break
        }
    }
}
