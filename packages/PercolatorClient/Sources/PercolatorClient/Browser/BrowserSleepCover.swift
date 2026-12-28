import Foundation
import Observation
import PercolatorProtocol

/// The last view of a tab that was asleep (#1666), over its page from when it is shown until the woken page has loaded.
/// One per shown tab view; `follow` is told every change.
@MainActor @Observable
public final class BrowserSleepCover {
    /// How long the picture stays over a page that shows but never finishes loading.
    public static let limit: Duration = .seconds(5)

    public private(set) var picture: Data?
    /// The tab was asleep since this view shows it, and its page hasn't loaded.
    @ObservationIgnored private var covering = false
    @ObservationIgnored private var fetching: Task<Void, Never>?
    @ObservationIgnored private(set) var timer: Task<Void, Never>?
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    public init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) { self.sleep = sleep }

    isolated deinit {
        fetching?.cancel()
        timer?.cancel()
    }

    /// `pageShows`: the viewer has the page (a context, a video frame); `failed`: it explains a failure instead.
    public func follow(asleep: Bool, loading: Bool, pageShows: Bool, failed: Bool, fetch: @escaping @MainActor () async -> Data?) {
        if failed { return end() }
        if asleep {
            guard !covering else { return }
            covering = true
            fetching = Task { [weak self] in
                let data = await fetch()
                guard !Task.isCancelled, let self, self.covering else { return }
                self.picture = data
            }
            return
        }
        guard covering, pageShows else { return }
        guard loading else { return end() }
        guard timer == nil else { return }
        timer = Task { [weak self, sleep] in
            guard (try? await sleep(Self.limit)) != nil, !Task.isCancelled else { return }
            self?.end()
        }
    }

    /// The view is gone or shows something else.
    public func end() {
        covering = false
        fetching?.cancel()
        timer?.cancel()
        fetching = nil
        timer = nil
        if picture != nil { picture = nil }
    }
}
