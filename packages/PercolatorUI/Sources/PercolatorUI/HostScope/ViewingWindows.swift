import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Which host and session each window (Mac) or scene (iOS) is showing. Keyed by host: equal session ids on two hosts are
/// different sessions. The Mac app keeps one for the active window (notification controllers, observed: each re-sends
/// its store's filter when its host's set changes) and one for on-screen windows; iOS one for its foreground scenes
/// (`session.visible`, #728).
@MainActor @Observable
public final class ViewingWindows {
    private var shownByWindow: [UUID: HostSession] = [:]

    public init() {}

    public var all: Set<HostSession> { Set(shownByWindow.values) }

    /// What windows show on `host`.
    public func sessions(on host: HostRef) -> Set<SessionID> {
        Set(shownByWindow.values.filter { $0.host == host }.map(\.session))
    }

    /// `shown` nil: the window shows nothing (any more), or is gone.
    public func set(_ window: UUID, _ shown: HostSession?) { shownByWindow[window] = shown }
}
