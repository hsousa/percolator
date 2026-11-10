import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The decoder each remote tab's media session feeds (#317), and the pixel budget its attach asks for. The registry's
/// `make` takes both when it builds the session (the first view of the tab), so the budget is fixed for the session's
/// life (v1: a resize never re-attaches; the daemon scales the page video into it).
@MainActor
final class BrowserMediaDecoders {
    /// Budget when nothing better is known: 1920 x 1080.
    nonisolated static let defaultMaxPixels = 1920 * 1080

    private var decoders: [BrowserTabKey: LaneDecoder] = [:]
    private var budgets: [BrowserTabKey: Int] = [:]

    /// Pixels of a view of `size` points at `scale`, clamped to `BrowserMediaAttachParams.maxPixelsRange`; an empty or
    /// non-finite size (not laid out yet) -> `defaultMaxPixels`.
    nonisolated static func maxPixels(size: CGSize, scale: CGFloat) -> Int {
        let range = BrowserMediaAttachParams.maxPixelsRange
        let s = scale.isFinite && scale > 0 ? scale : 1
        let pixels = Double(size.width * s) * Double(size.height * s)
        guard pixels.isFinite, pixels > 0 else { return min(max(defaultMaxPixels, range.lowerBound), range.upperBound) }
        return Int(min(max(pixels, Double(range.lowerBound)), Double(range.upperBound)))
    }

    /// Set before acquiring the key's session (only the first view's counts).
    func setBudget(_ pixels: Int, for key: BrowserTabKey) { budgets[key] = pixels }

    /// The registry's: a fresh decoder for a new session of `key` (replaces an old one's).
    func make(_ key: BrowserTabKey) -> LaneDecoder {
        let decoder = LaneDecoder()
        decoders[key] = decoder
        return decoder
    }

    /// The registry's: the budget for a new session of `key` (taken).
    func takeBudget(_ key: BrowserTabKey) -> Int { budgets.removeValue(forKey: key) ?? Self.defaultMaxPixels }

    func decoder(for key: BrowserTabKey) -> LaneDecoder? { decoders[key] }

    /// After a release left the key without a session.
    func forget(_ key: BrowserTabKey) {
        decoders[key] = nil
        budgets[key] = nil
    }
}

extension RefCountedSessions where Key == BrowserTabKey, Session == BrowserMediaSession {
    /// The Mac's remote media views: each session's decoder and budget from `decoders`.
    @MainActor
    convenience init(store: DaemonStore, decoders: BrowserMediaDecoders) {
        self.init { key in
            BrowserMediaSession(key: key, topic: SessionTopic(store, session: key.session), source: { store.browserMediaSource },
                                sink: decoders.make(key), maxPixels: decoders.takeBudget(key))
        }
    }
}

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

    static func of(phase: BrowserMediaPhase, hasVideo: Bool) -> BrowserRemoteOverlayContent {
        switch phase {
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
/// video (`BrowserVideoView`) with the input layer on top. Holds a `HostScope.browserMedia` lease while shown, taken once
/// the view has a size (the budget is the view's backing pixels): from the first non-zero geometry, and again on every
/// appear with the last size (SwiftUI can bring the view back with its state and an unchanged size, which reports no
/// geometry change). Never sends `browser.geometry`: a remote viewer
/// doesn't resize the page. No native UI (menus, file choosers, permission prompts) for remote viewers.
struct BrowserRemoteTabView: View {
    let tabID: BrowserTabID
    let session: Session
    let scene: SceneModel
    let host: HostScope
    @Environment(\.displayScale) private var displayScale
    @State private var lease: SessionLease<BrowserMediaSession>?
    /// The last laid-out size (kept across disappear/appear).
    @State private var size: CGSize = .zero
    @State private var viewport = BrowserRemoteViewport()
    @State private var restarts = BrowserRemoteRestarts()

    private var key: BrowserTabKey { BrowserTabKey(session: session.id, tab: tabID) }
    private var tabExists: Bool { session.browserTabs?.contains { $0.id == tabID } == true }
    /// The overlay explains an ended or failed stream: the empty state steps aside.
    private var overlayShowsFailure: Bool {
        guard let media = lease?.session else { return false }
        return BrowserRemoteOverlayContent.of(phase: media.phase, hasVideo: media.hasPicture).isFailure
    }

    var body: some View {
        VStack(spacing: 0) {
            BrowserHostToolbar(tabID: tabID, session: session, scene: scene, host: host)
            Divider()
            ZStack {
                if let media = lease?.session, let decoder = host.browserMediaDecoders.decoder(for: key) {
                    BrowserRemotePicture(media: media, decoder: decoder, viewport: viewport)
                    BrowserRemoteSurfaceHost(viewport: viewport, actions: Self.actions(media), onFocus: focusHandler())
                    BrowserRemoteOverlay(media: media, restarts: restarts, tabExists: tabExists)
                } else {
                    Color.clear
                }
                BrowserDaemonEmptyState(
                    tabID: tabID, session: session, scene: scene, host: host, overlayShowsFailure: overlayShowsFailure)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { newSize in
                size = newSize
                attachIfNeeded()
            })
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-surface")
        .onAppear {
            scene.mediaTabAppeared(tabID)
            attachIfNeeded()
        }
        .onChange(of: scene.browserMediaRestartRequests[tabID]) { lease?.session.start() }  // no-op while running
        .onDisappear {
            restarts.cancel()
            scene.mediaTabDisappeared(tabID)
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
    }

    /// Like `BrowserHostTabView`: a click or keyboard focus on the page makes this tab the scene's focused browser.
    private func focusHandler() -> @MainActor () -> Void {
        let store = host.store
        let sessionID = session.id
        return scene.browserFocusHandler(tabID) { [weak store] in store?.session(sessionID) }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let content = BrowserRemoteOverlayContent.of(phase: media.phase, hasVideo: media.hasPicture)  // first decoded frame, not the config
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
