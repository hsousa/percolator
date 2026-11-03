import Foundation
import PercolatorProtocol

/// When a browser tab's page follows the daemon and what it reports (#255). The daemon owns the tab's URL; each client
/// keeps its own history. A client loads the daemon's URL only when that URL changed and differs from what the client
/// last committed, and reports only its own navigations (a daemon-started load only when it redirected), so
/// `browser.update` never bounces between clients. Pure; the Mac app's `BrowserPage` drives it.
public struct BrowserSync: Equatable, Sendable {
    /// The URL this client last committed, or loaded from the daemon.
    public private(set) var known: String?
    /// The daemon URL last seen: a session event that only changed the title is not a new URL.
    public private(set) var seenDaemonURL: String?
    /// The URL this client last reported.
    public private(set) var lastSent: String?
    /// URLs this client reported whose echo hasn't arrived yet, oldest first, at most `maxUnechoed`: a late echo of an
    /// earlier report (B echoed after C was committed) is not a navigation to load. Cleared when `receive` loads a
    /// foreign URL.
    public private(set) var unechoed: [String] = []
    public static let maxUnechoed = 8
    /// The daemon URL this client started loading (`receive` returned true) whose load hasn't committed or failed yet:
    /// its commit, if elsewhere, is a redirect.
    public private(set) var daemonLoad: String?
    /// The daemon URL this client last reported a redirect for. A daemon URL that redirects somewhere new on every load
    /// is reported once, not on each load (two windows could otherwise leapfrog each other's reports); another daemon
    /// URL replaces it.
    public private(set) var redirectReportedFor: String?

    public init() {}

    /// The daemon's tab arrived or changed. True when this client must load `daemonURL`.
    public mutating func receive(_ daemonURL: String) -> Bool {
        defer { seenDaemonURL = daemonURL }
        guard daemonURL != seenDaemonURL, !daemonURL.isEmpty else { return false }
        if let echoed = unechoed.firstIndex(of: daemonURL) {
            // This client's own report coming back (perhaps behind newer ones): nothing to load.
            unechoed.removeSubrange(...echoed)
            return false
        }
        guard daemonURL != known else { return false }
        // A foreign URL is loaded: any later echo of an earlier report is the daemon's newer state, not a stale echo.
        unechoed.removeAll()
        known = daemonURL
        daemonLoad = daemonURL
        return true
    }

    /// A main-frame navigation committed at `url`. The daemon's own URL (its load or a reload) reports nothing; any other
    /// URL, a redirect's final one included, goes out like a person's navigation (its echo loads nothing), except a
    /// redirect of a daemon URL this client already reported a redirect for. The update to send, if any.
    public mutating func committed(_ url: String, daemon: BrowserTab) -> BrowserUpdateParams? {
        known = url
        let loaded = daemonLoad
        daemonLoad = nil
        guard BrowserURL.isWeb(url), !BrowserURL.isSamePage(url, daemon.url) else { return nil }
        if let loaded {
            guard loaded != redirectReportedFor else { return nil }
            redirectReportedFor = loaded
        }
        lastSent = url
        unechoed.append(url)
        if unechoed.count > Self.maxUnechoed { unechoed.removeFirst(unechoed.count - Self.maxUnechoed) }
        return BrowserUpdateParams(tabID: daemon.id, url: url)
    }

    /// A load failed before committing. A load the person started is still reported, so every client names where the
    /// tab tried to go (its title falls back to host:port).
    public mutating func failed(_ url: String, daemon: BrowserTab) -> BrowserUpdateParams? {
        committed(url, daemon: daemon)
    }

    /// The page's title changed. Reported for the URL this client shows when that is the daemon's page (under the
    /// daemon's spelling: `http://h` shows as `http://h/`, and the daemon drops a title for another URL text) or the
    /// one this client last reported (its echo may not have arrived); not when the daemon already has it.
    public func titleChanged(_ title: String?, url: String, daemon: BrowserTab) -> BrowserUpdateParams? {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, url == known else { return nil }
        if BrowserURL.isSamePage(url, daemon.url) {
            guard title != daemon.title else { return nil }
            return BrowserUpdateParams(tabID: daemon.id, url: daemon.url, title: title)
        }
        guard url == lastSent else { return nil }
        return BrowserUpdateParams(tabID: daemon.id, url: url, title: title)
    }
}

/// Coalesces a page's title reports (#255): each one saves the session and goes to every client, and a page may change
/// `document.title` many times a second. The first title opens a window of `interval`; the latest title in it goes out
/// when it ends (`flush`), so at most one report per window. Commits are never delayed: they go out at once, and a
/// pending title for another page is dropped (the daemon would ignore it anyway). Pages compare by
/// `BrowserURL.isSamePage`: a title goes out under the daemon's spelling, the page commits its own. Pure; the caller
/// runs the timer.
public struct BrowserTitleCoalescer: Equatable, Sendable {
    public static let interval: TimeInterval = 0.5
    /// The title report waiting for the window to end.
    public private(set) var pending: BrowserUpdateParams?
    /// A window is open: its flush is already scheduled.
    public private(set) var isScheduled = false

    public init() {}

    /// Holds `update` as the latest title. The time to flush when this opens a window (the caller schedules it); nil
    /// while one is open.
    public mutating func submit(_ update: BrowserUpdateParams, now: Date) -> Date? {
        pending = update
        guard !isScheduled else { return nil }
        isScheduled = true
        return now.addingTimeInterval(Self.interval)
    }

    /// The window ended: the title to report, if any; the next title opens a new window.
    public mutating func flush() -> BrowserUpdateParams? {
        defer {
            pending = nil
            isScheduled = false
        }
        return pending
    }

    /// The page's title for `url` is already the daemon's: an earlier pending title for it is stale.
    public mutating func titleUnchanged(url: String) {
        if let pending, BrowserURL.isSamePage(pending.url, url) { self.pending = nil }
    }

    /// The page committed `url`: a pending title for another page is stale.
    public mutating func committed(_ url: String) {
        if let pending, !BrowserURL.isSamePage(pending.url, url) { self.pending = nil }
    }
}
