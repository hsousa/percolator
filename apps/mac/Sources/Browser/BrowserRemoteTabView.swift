import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What shows over a remote page's video (pure: `BrowserRemoteOverlayTests`).
enum BrowserRemoteOverlayContent: Equatable {
    case none
    /// Attaching, or attached and waiting for the first frame.
    case connecting
    case reconnecting
    /// `tabGone` and the tab no longer in the session (closed elsewhere); while it still exists the view restarts the
    /// video by itself (`BrowserRemoteRestarts`) and Reload / Try Again attach again.
    case tabGone
    /// The host's browser service stopped, or another view took the stream.
    case ended(String)
    case failed(String)

    /// `surface`: the inspector's (#418) ends name the inspector, never the page.
    static func of(phase: BrowserMediaPhase, hasVideo: Bool, surface: BrowserSurface = .page) -> BrowserRemoteOverlayContent {
        if surface == .inspector {
            switch phase {
            case .ended(.tabGone): return .ended("The inspector closed.")
            case .ended(.stopped), .ended(.hostUnavailable): break
            case .ended: return .ended("This inspector is shown elsewhere.")
            case .startTimedOut: return .failed("The host didn't start sending the inspector.")
            case .idle, .attaching, .streaming, .reconnecting, .failed: break
            }
        }
        return switch phase {
        case .idle, .attaching: .connecting
        case .streaming: hasVideo ? .none : .connecting
        case .reconnecting: .reconnecting
        case .ended(.tabGone): .tabGone
        case .ended(.stopped), .ended(.hostUnavailable): .ended("The browser on the host stopped.")
        case .ended: .ended("This page is shown elsewhere.")
        case .failed(let message): .failed(message)
        case .startTimedOut: .failed("The host didn't start sending this page.")
        }
    }

    var title: String? {
        switch self {
        case .none, .connecting: nil
        case .reconnecting: "Reconnecting…"
        case .tabGone: "The host closed this page."
        case .ended(let message), .failed(let message): message
        }
    }

    /// Ended or failed: the overlay explains, the dev-server empty state stays away.
    var isFailure: Bool {
        switch self {
        case .tabGone, .ended, .failed: true
        case .none, .connecting, .reconnecting: false
        }
    }

    /// Ended and failed views can try again (`BrowserMediaSession.start()`); reconnecting retries on its own.
    var offersRetry: Bool {
        switch self {
        case .tabGone, .ended, .failed: true
        case .none, .connecting, .reconnecting: false
        }
    }
}

/// Restarts a remote tab's video after `.ended(.tabGone)` while the tab still exists in its session (`tab.dropped`, a
/// host page recreated on the next request: the tab is not closed). Bounded: `delays.count` tries in a row, each after
/// its delay; a stream reaching `.streaming` resets the count.
@MainActor
final class BrowserRemoteRestarts {
    static let delays: [Duration] = [.milliseconds(500), .seconds(2)]
    private let sleep: @Sendable (Duration) async throws -> Void
    private var attempts = 0
    /// The scheduled restart (tests await it).
    private(set) var pending: Task<Void, Never>?

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) { self.sleep = sleep }

    func phaseChanged(_ phase: BrowserMediaPhase, tabExists: Bool, restart: @escaping @MainActor () -> Void) {
        switch phase {
        case .streaming:
            attempts = 0
        case .ended(.tabGone):
            guard tabExists, pending == nil, attempts < Self.delays.count else { return }
            let delay = Self.delays[attempts]
            attempts += 1
            let sleep = sleep
            pending = Task { [weak self] in
                let slept = (try? await sleep(delay)) != nil
                self?.pending = nil
                if slept, !Task.isCancelled { restart() }
            }
        default:
            break
        }
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}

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

    private var isPage: Bool { key.surface == .page }

    var body: some View {
        ZStack {
            if let media = lease?.session, let decoder = host.browserMediaDecoders.decoder(for: key) {
                BrowserRemotePicture(media: media, decoder: decoder, viewport: viewport)
                BrowserRemoteSurfaceHost(
                    viewport: viewport, actions: Self.actions(media), onFocus: focusHandler(), surface: key.surface,
                    onHistory: historyHandler())
                BrowserRemoteOverlay(media: media, restarts: restarts, tabExists: surfaceExists, surface: key.surface)
            } else {
                Color.clear
            }
            accessory(lease?.session)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { newSize in
            size = newSize
            attachIfNeeded()
            sendSurfaceSize()
        })
        .onAppear {
            if isPage { scene.mediaTabAppeared(key.tab) }
            attachIfNeeded()
        }
        .onChange(of: scene.browserMediaRestartRequests[key.tab]) { lease?.session.start() }  // no-op while running
        .onDisappear {
            restarts.cancel()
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
