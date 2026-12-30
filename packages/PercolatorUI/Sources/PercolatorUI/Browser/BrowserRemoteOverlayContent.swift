import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// What shows over a remote page's video (pure: `BrowserRemoteOverlayTests`). Both apps' remote viewers (#317, #444).
public enum BrowserRemoteOverlayContent: Equatable, Sendable {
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
    public static func of(phase: BrowserMediaPhase, hasVideo: Bool, surface: BrowserSurface = .page) -> BrowserRemoteOverlayContent {
        if surface == .inspector {
            switch phase {
            case .ended(.tabGone): return .ended(String(localized: "The inspector closed.", bundle: #bundle))
            case .ended(.stopped), .ended(.hostUnavailable): break
            case .ended: return .ended(String(localized: "This inspector is shown elsewhere.", bundle: #bundle))
            case .startTimedOut: return .failed(String(localized: "The host didn't start sending the inspector.", bundle: #bundle))
            case .idle, .attaching, .streaming, .reconnecting, .failed: break
            }
        }
        return switch phase {
        case .idle, .attaching: .connecting
        case .streaming: hasVideo ? .none : .connecting
        case .reconnecting: .reconnecting
        case .ended(.tabGone): .tabGone
        case .ended(.stopped), .ended(.hostUnavailable): .ended(String(localized: "The browser on the host stopped.", bundle: #bundle))
        case .ended: .ended(String(localized: "This page is shown elsewhere.", bundle: #bundle))
        case .failed(let message): .failed(message)
        case .startTimedOut: .failed(String(localized: "The host didn't start sending this page.", bundle: #bundle))
        }
    }

    public var title: String? {
        switch self {
        case .none, .connecting: nil
        case .reconnecting: String(localized: "Reconnecting…", bundle: #bundle)
        case .tabGone: String(localized: "The host closed this page.", bundle: #bundle)
        case .ended(let message), .failed(let message): message
        }
    }

    /// Ended or failed: the overlay explains, the dev-server empty state stays away.
    public var isFailure: Bool {
        switch self {
        case .tabGone, .ended, .failed: true
        case .none, .connecting, .reconnecting: false
        }
    }

    /// Ended and failed views can try again (`BrowserMediaSession.start()`); reconnecting retries on its own.
    public var offersRetry: Bool { isFailure }
}

/// Restarts a remote tab's video after `.ended(.tabGone)` while the tab still exists in its session (`tab.dropped`, a
/// host page recreated on the next request: the tab is not closed). Bounded: `delays.count` tries in a row, each after
/// its delay; a stream reaching `.streaming` resets the count.
@MainActor
public final class BrowserRemoteRestarts {
    public static let delays: [Duration] = [.milliseconds(500), .seconds(2)]
    private let sleep: @Sendable (Duration) async throws -> Void
    private var attempts = 0
    /// The scheduled restart (tests await it).
    public private(set) var pending: Task<Void, Never>?

    public init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) { self.sleep = sleep }

    public func phaseChanged(_ phase: BrowserMediaPhase, tabExists: Bool, restart: @escaping @MainActor () -> Void) {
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

    public func cancel() {
        pending?.cancel()
        pending = nil
    }
}

/// The video placement both the picture and the input layer of one remote tab view use (#317): the surface writes the
/// view size and the zoom (pinch), the tab the video size.
@MainActor @Observable
public final class BrowserRemoteViewport {
    public var mapping = BrowserVideoMapping(viewSize: .zero, videoSize: .zero)

    public init() {}

    /// Where the page is drawn, for what is placed on it (notes, the agent's cursor); nil while there is no picture.
    public var pageGeometry: PageNotesGeometry? {
        mapping.videoRect.isEmpty ? nil : PageNotesGeometry(display: mapping.displayRect, clip: mapping.videoRect)
    }
}
