import Foundation
import PercolatorClient
import PercolatorProtocol

// Notices whose words are shared; each says what it is, `NoticeStack` how it looks (#1513).

/// A terminal's notices: its shell ended, or the daemon brought it back with a new one.
public enum TerminalNoticeCard {
    public static let restart = "terminal-restart"

    public static let exited = Notice(
        .terminalExited, .info, title: String(localized: "The shell exited.", bundle: #bundle), titleID: "terminal-exited",
        actions: [.init(id: restart, title: String(localized: "Restart Terminal", bundle: #bundle))])

    /// `occurrence` tells one restore from the next.
    public static func restored(occurrence: String) -> Notice {
        Notice(
            .terminalRestored, .info,
            title: String(
                localized: "The daemon restarted. Your scrollback is kept; the shell is new, so running programs and shell state are gone.",
                bundle: #bundle),
            titleID: "terminal-restored", isEvent: true, dismissID: "terminal-restored-dismiss", occurrence: occurrence)
    }
}

extension BrowserSiteClearModel.Notice {
    /// How clearing a site's data ended.
    public var card: Notice {
        switch self {
        case .cleared(let site):
            Notice(
                .browserSiteData, .info, title: BrowserSiteClear.clearedNotice(site: site), titleID: "browser-clear-cleared",
                isEvent: true, dismissID: "browser-clear-dismiss", occurrence: site)
        case .failed(let message):
            Notice(
                .browserSiteData, .error, title: message, titleID: "browser-clear-error", titleLines: 2, isEvent: true, dismissID: "browser-clear-dismiss")
        }
    }
}

extension DaemonRestartPresentation {
    public static let detailsID = "daemon-restart-details"

    /// The pending restart as a card: its info button opens the popover, which has the busy sessions and the hold toggle.
    public func notice(host: HostRef) -> Notice {
        let details = rows.isEmpty && hold == nil ? [] : [
            Notice.Action(id: Self.detailsID, title: String(localized: "Details", bundle: #bundle), symbol: "info.circle")
        ]
        return Notice(
            .daemonRestart, .info, host: host, symbol: "arrow.clockwise.circle.fill", title: summary, titleID: "daemon-restart-title",
            details: note.map { [.init($0)] } ?? [], showsProgress: showsSpinner,
            actions: details + actions.map { Notice.Action(id: $0.noticeID, title: $0.title, help: $0.help, isDestructive: $0.isDestructive) })
    }

    /// While a drain holds new work and still waits: "Studio restarts when its agents are idle. New prompts wait until
    /// then." For clients that can't control the daemon (iOS): nothing to press.
    public static func holdingNotice(_ drain: DaemonDrain?, hostName: String, host: HostRef) -> Notice? {
        guard let drain, drain.holds, !drain.isIdle else { return nil }
        let title = drain.action == .quit
            ? String(localized: "\(hostName) quits when its agents are idle. New prompts wait until then.", bundle: #bundle)
            : String(localized: "\(hostName) restarts when its agents are idle. New prompts wait until then.", bundle: #bundle)
        return Notice(.daemonHolding, .info, host: host, symbol: "clock.arrow.circlepath", title: title)
    }

    /// The action a card's button stands for.
    public func action(noticeID: String) -> Action? { actions.first { $0.noticeID == noticeID } }
}

extension DaemonRestartPresentation.Action {
    var noticeID: String {
        switch self {
        case .restartWhenIdle: "daemon-restart-notice-when-idle"
        case .stopNow: "daemon-restart-notice-now"
        case .cancel: "daemon-restart-notice-cancel"
        }
    }
}

extension DatabaseProblemPresentation {
    public func notice(host: HostRef) -> Notice {
        Notice(.databaseProblem, .error, host: host, title: title, details: [.init(message)])
    }
}

extension HostStateModel {
    /// Another host reports the same id: the one state that is a notice, the others replace the content.
    public func conflictNotice(host: HostRef, device: String) -> Notice? {
        guard case .hostIDConflict = self else { return nil }
        return Notice(.hostIDConflict, .warning, host: host, title: detail(device: device))
    }
}

extension TrustReviewText {
    public static let reviewID = "trust-review-button"

    /// Commands or Claude files nobody approved.
    public static func notice(_ status: ProjectTrustStatus, host: HostRef) -> Notice {
        Notice(
            .trust, .warning, host: host, symbol: "lock.shield.fill", title: banner(status),
            actions: [.init(id: reviewID, title: String(localized: "Review…", bundle: #bundle))])
    }

    /// The same for a client without a trust review (iOS): what waits and what that costs, nothing to press.
    public static func readOnlyNotice(_ status: ProjectTrustStatus, host: HostRef) -> Notice {
        Notice(.trustReadOnly, .warning, host: host, symbol: "lock.shield.fill", title: banner(status))
    }
}

extension VMScreenRunNotice {
    public static let setUpID = "vm-screen-run-set-up"

    public static func notice(host: HostRef) -> Notice {
        Notice(
            .vmScreenRun, .info, host: host, symbol: "display",
            title: String(localized: "A UI test ran on this Mac's screen. Set up a VM to run UI tests without taking it over.", bundle: #bundle),
            titleID: "vm-screen-run-message", actions: [.init(id: setUpID, title: String(localized: "Set Up…", bundle: #bundle))],
            isEvent: true, dismissID: "vm-screen-run-dismiss")
    }
}
