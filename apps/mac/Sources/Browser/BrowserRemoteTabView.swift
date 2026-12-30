import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// A remote host's browser tab (#317, #320, `BrowserBackend.Kind.remoteMedia`): the shared daemon toolbar over the host page's
/// video (`BrowserRemoteMediaView`) with the input layer on top. Never sends `browser.geometry`: a remote viewer doesn't
/// resize the page. No native UI (menus, file choosers, permission prompts) for remote viewers. The tab's open inspector
/// (#418) docks below the page like on This Mac (`BrowserInspectorSplitView`), as a second media view over the tab's
/// `.inspector` key.
struct BrowserRemoteTabView: View {
    let tabID: BrowserTabID
    let session: Session
    let scene: SceneModel
    let host: HostScope

    private var tab: BrowserTab? { session.browserTabs?.first { $0.id == tabID } }
    /// The daemon has the tab's inspector open: docked below the page; nil again (closed, crash, host restart) collapses it.
    private var showsInspector: Bool { BrowserInspectorCommand.isOpen(tab) }

    var body: some View {
        VStack(spacing: 0) {
            BrowserHostToolbar(tabID: tabID, session: session, scene: scene, host: host)
            Divider()
            BrowserInspectorSplitView(tabID: tabID, showsInspector: showsInspector, splits: host.browserInspectorSplits) {
                BrowserRemoteMediaView(key: BrowserTabKey(session: session.id, tab: tabID), scene: scene, host: host,
                                       surfaceExists: tab != nil) { media in
                    BrowserDaemonEmptyState(
                        tabID: tabID, session: session, scene: scene, host: host,
                        overlayShowsFailure: media.map { BrowserRemoteOverlayContent.of(phase: $0.phase, hasVideo: $0.hasPicture).isFailure } ?? false)
                }
            } inspector: {
                BrowserRemoteMediaView(key: BrowserTabKey(session: session.id, tab: tabID, surface: .inspector), scene: scene, host: host,
                                       surfaceExists: showsInspector) { _ in EmptyView() }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-surface")
    }
}

/// One remote surface of a tab as video (#317; the page, or its inspector #418): picture, input layer, overlay. Holds a
/// `HostScope.browserMedia` lease for `key` while shown, taken once the view has a size (the budget is the view's
/// backing pixels): from the first non-zero geometry, and again on every appear with the last size (SwiftUI can bring
/// the view back with its state and an unchanged size, which reports no geometry change). Only the page counts as a
/// shown media tab (`SceneModel.mediaTabAppeared`). `surfaceExists`: a `tabGone` restarts the stream only while the
/// surface still exists (the tab in its session; the inspector open). `accessory` sits over it, given the media.
struct BrowserRemoteMediaView<Accessory: View>: View {
    let key: BrowserTabKey
    let scene: SceneModel
    let host: HostScope
    let surfaceExists: Bool
    @ViewBuilder let accessory: (BrowserMediaSession?) -> Accessory
    @Environment(\.displayScale) private var displayScale
    @State private var lease: SessionLease<BrowserMediaSession>?
    /// The last laid-out size (kept across disappear/appear).
    @State private var size: CGSize = .zero
    @State private var viewport = BrowserRemoteViewport()
    @State private var restarts = BrowserRemoteRestarts()
    @State private var notesFocus = PageNotesFocus()

    /// The page's notes mode (#1646); the inspector has none.
    private var notes: TabNotesModel? {
        isPage ? scene.notesModel(for: BrowserTabKey(session: key.session, tab: key.tab), store: host.store) : nil
    }
    private var notesInput: PageNotesInput? {
        guard let notes, notes.isActive else { return nil }
        return PageNotesInput(model: notes) { notesFocus.message += 1 }
    }

    /// The find bar gave the keys back.
    private var pageFindRequests: Int { isPage ? scene.findModel(for: key.tab, store: host.store).pageFocusRequests : 0 }

    private var isPage: Bool { key.surface == .page }

    var body: some View {
        ZStack {
            if let media = lease?.session, let decoder = host.browserMediaDecoders.decoder(for: key) {
                BrowserRemotePicture(media: media, decoder: decoder, viewport: viewport)
                BrowserRemoteSurfaceHost(
                    viewport: viewport, actions: Self.actions(media), onFocus: focusHandler(), surface: key.surface,
                    onHistory: historyHandler(), notes: notesInput, focusRequests: notesFocus.page + pageFindRequests)
                if isPage { BrowserRemoteSleepPicture(media: media, key: key, store: host.store) }
                if isPage { BrowserRemoteAgentOverlay(media: media, key: key, scene: scene, host: host, viewport: viewport) }
                BrowserRemoteOverlay(media: media, restarts: restarts, tabExists: surfaceExists, surface: key.surface)
            } else {
                Color.clear
            }
            accessory(lease?.session)
            if let notes { BrowserRemoteNotesLayer(model: notes, scene: scene, host: host, viewport: viewport, focus: $notesFocus) }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { newSize in
            size = newSize
            attachIfNeeded()
            sendSurfaceSize()
        })
        .onAppear {
            if isPage { scene.mediaTabAppeared(key.tab) }
            notes?.setShown(true)
            attachIfNeeded()
        }
        .onChange(of: scene.browserMediaRestartRequests[key.tab]) { lease?.session.start() }  // no-op while running
        .onDisappear {
            restarts.cancel()
            notes?.setShown(false)
            if isPage { scene.mediaTabDisappeared(key.tab) }
            guard let lease else { return }
            self.lease = nil
            lease.release()
            if host.browserMedia.existing(key) == nil { host.browserMediaDecoders.forget(key) }
        }
    }

    /// Takes the lease once there is a size (the budget is that size's backing pixels); nothing while one is held.
    private func attachIfNeeded() {
        guard lease == nil, size.width > 0, size.height > 0 else { return }
        host.browserMediaDecoders.setBudget(BrowserMediaDecoders.maxPixels(size: size, scale: displayScale), for: key)
        lease = SessionLease.acquire(key, from: host.browserMedia)
        sendSurfaceSize()
    }

    /// The inspector's pane size lays out its host surface (#418; the media session sends it while streaming). The page's
    /// is never sent: a remote viewer doesn't resize the page.
    private func sendSurfaceSize() {
        guard !isPage, let media = lease?.session else { return }
        media.setSurfaceSize(width: Int(size.width.rounded()), height: Int(size.height.rounded()), scale: Double(displayScale))
    }

    /// A mouse's back/forward button over the page (#374); the inspector's surface has none.
    private func historyHandler() -> (@MainActor (BrowserHistoryStep) -> Void)? {
        guard isPage else { return nil }
        let tab = key.tab, session = key.session, host = host, scene = scene
        return { step in BrowserHostToolbar.mouseStep(step, tab, session: session, host: host, scene: scene) }
    }

    /// Like `BrowserHostTabView`: a click or keyboard focus on the page (or its inspector) makes this tab the scene's
    /// focused browser.
    private func focusHandler() -> @MainActor () -> Void {
        let store = host.store
        let sessionID = key.session
        return scene.browserFocusHandler(key.tab) { [weak store] in store?.session(sessionID) }
    }

    private static func actions(_ media: BrowserMediaSession) -> BrowserRemoteSurfaceView.Actions {
        BrowserRemoteSurfaceView.Actions(
            send: { [weak media] input in media?.send(input) },
            copySelection: { [weak media] cut in await media?.copySelection(cut: cut) })
    }
}

/// The notes over the video, placed by its mapping (a leaf: zooming and size changes never re-run the tab body).
private struct BrowserRemoteNotesLayer: View {
    let model: TabNotesModel
    let scene: SceneModel
    let host: HostScope
    let viewport: BrowserRemoteViewport
    @Binding var focus: PageNotesFocus

    var body: some View {
        BrowserNotesLayer(model: model, scene: scene, host: host, geometry: viewport.pageGeometry, focus: $focus)
    }
}

/// The video, fed the session's video size (a leaf: frames and size changes never re-run the tab body).
private struct BrowserRemotePicture: View {
    let media: BrowserMediaSession
    let decoder: LaneDecoder
    let viewport: BrowserRemoteViewport

    var body: some View {
        BrowserVideoView(decoder: decoder, mapping: viewport.mapping)
            .onChange(of: media.videoSize, initial: true) { _, size in
                let videoSize = size ?? .zero
                if viewport.mapping.videoSize != videoSize { viewport.mapping.videoSize = videoSize }
            }
            .accessibilityHidden(true)
    }
}

/// The woken tab's last view until its video shows the loaded page (#1666). A leaf view, like the overlay.
private struct BrowserRemoteSleepPicture: View {
    let media: BrowserMediaSession
    let key: BrowserTabKey
    let store: DaemonStore

    var body: some View {
        BrowserSleepPicture(
            tabID: key.tab, tab: store.session(key.session)?.browserTabs?.first { $0.id == key.tab }, store: store,
            pageShows: media.hasPicture,
            failed: BrowserRemoteOverlayContent.of(phase: media.phase, hasVideo: media.hasPicture).isFailure, fits: true)
    }
}

/// The driving agent's cursor, badge and glow while the page's video shows (not under "Reconnecting…"). A leaf view.
private struct BrowserRemoteAgentOverlay: View {
    let media: BrowserMediaSession
    let key: BrowserTabKey
    let scene: SceneModel
    let host: HostScope
    let viewport: BrowserRemoteViewport

    var body: some View {
        if BrowserRemoteOverlayContent.of(phase: media.phase, hasVideo: media.hasPicture) == .none {
            BrowserAgentCursorLayer(key: key, store: host.store, geometry: viewport.pageGeometry)
            BrowserAgentOverlay(key: key, scene: scene, host: host)
        }
    }
}

private struct BrowserRemoteOverlay: View {
    let media: BrowserMediaSession
    let restarts: BrowserRemoteRestarts
    let tabExists: Bool
    let surface: BrowserSurface
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let content = BrowserRemoteOverlayContent.of(phase: media.phase, hasVideo: media.hasPicture, surface: surface)  // first decoded frame, not the config
        Group {
            switch content {
            case .none:
                EmptyView()
            case .connecting:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("browser-remote-connecting")
            case .reconnecting:
                Label(content.title ?? "", systemImage: "wifi.exclamationmark")
                    .font(.callout)
                    .padding(.horizontal, Spacing.m)
                    .padding(.vertical, Spacing.xs)
                    .background(.regularMaterial, in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(Spacing.s)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("browser-remote-reconnecting")
            case .tabGone, .ended, .failed:
                ContentUnavailableView {
                    Label(content.title ?? "", systemImage: "rectangle.dashed")
                } actions: {
                    if content.offersRetry {
                        Button("Try Again") { media.start() }.accessibilityIdentifier("browser-remote-retry")
                    }
                }
                .emptyStateFill()
                .background(Color(nsColor: .textBackgroundColor))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("browser-remote-ended")
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: content)
        .onChange(of: media.phase, initial: true) { _, phase in
            weak let session = media
            restarts.phaseChanged(phase, tabExists: tabExists) { session?.start() }
        }
    }
}
