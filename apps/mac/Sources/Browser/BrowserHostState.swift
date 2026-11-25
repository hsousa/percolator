import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// The host chip of a remote host's browser tab (#259): the connection's current name; nothing for This Mac.
enum BrowserHostChip {
    static func label(ref: HostRef, name: String) -> String? {
        guard case .remote(let id) = ref else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }
}

/// The URL of a daemon-toolbar tab (#323 local host, #317 remote media), as the daemon keeps it.
enum BrowserDaemonTabURL {
    /// The tab's URL; nil when blank or unparseable.
    static func page(_ tab: BrowserTab?) -> URL? {
        guard let tab, !tab.url.isEmpty else { return nil }
        return URL(string: tab.url)
    }

    /// Nothing loaded: no URL or `about:blank`.
    static func isBlank(_ url: String?) -> Bool {
        guard let url, !url.isEmpty else { return true }
        return url == "about:blank"
    }

    /// The empty state (dev servers, New Tab) shows over a tab that exists and has nothing loaded, unless the page
    /// overlay is showing a failure (unavailable, crashed, ended): that explanation wins over the dev servers.
    static func showsEmptyState(_ tab: BrowserTab?, overlayShowsFailure: Bool = false) -> Bool {
        guard let tab, !overlayShowsFailure else { return false }
        return isBlank(tab.url)
    }

    /// A blank tab asks for the address field's focus (a new tab: type straight away).
    static func shouldFocusAddress(_ tab: BrowserTab?) -> Bool { isBlank(tab?.url) }

    /// What Open in Default Browser hands THIS Mac: a web URL, except a remote host's loopback one (that is the host's
    /// localhost; this Mac's browser would load this Mac's port): nil.
    static func external(_ tab: BrowserTab?, isRemote: Bool) -> URL? {
        guard let url = page(tab), BrowserURL.isWeb(url.absoluteString) else { return nil }
        return isRemote && BrowserURL.isLoopback(url.absoluteString) ? nil : url
    }
}

/// Dev-server following (#257, #320): the session's `PortsSession` is leased only while the empty state or the Dev
/// servers popover shows (the daemon polls `lsof` only while someone follows).
enum BrowserPortsFollow {
    /// Pure: followed while the tab is empty or the popover is open.
    static func shouldFollow(isEmpty: Bool, popoverShown: Bool) -> Bool { isEmpty || popoverShown }

    /// Takes or gives back `lease`; idempotent (never a second lease, never a double release).
    @MainActor
    static func update<S>(_ lease: inout SessionLease<S>?, follows: Bool, acquire: () -> SessionLease<S>) {
        if follows {
            if lease == nil { lease = acquire() }
        } else {
            release(&lease)
        }
    }

    /// Gives `lease` back, once.
    @MainActor
    static func release<S>(_ lease: inout SessionLease<S>?) {
        guard let held = lease else { return }
        lease = nil
        held.release()
    }
}

/// Clear Cookies and Storage for the tab's site (#320): the target, wording and enablement. Pure
/// (`BrowserSiteClearTests`); the daemon-side rules are Settings > Browser sites' (`BrowserSitesPaneModel`).
enum BrowserSiteClear {
    /// What clearing the tab targets (`PublicSuffix.approvalSite`: the site, or a private host's own name, `localhost`
    /// for its aliases); nil for no URL, a non-web URL, or an IPv6 literal (the host rejects it).
    static func site(of tab: BrowserTab?) -> String? {
        guard let tab, let literal = PublicSuffix.site(forURL: tab.url), BrowserSitesPaneModel.canClear(literal),
              let site = PublicSuffix.approvalSite(forURL: tab.url) else { return nil }
        return site
    }

    static func isEnabled(site: String?, hostReadOnly: Bool, isClearing: Bool, hasProject: Bool) -> Bool {
        site != nil && !hostReadOnly && !isClearing && hasProject
    }

    static func menuTitle(site: String?) -> String {
        String(localized: "Clear Cookies and Storage for \(site ?? "This Site")…")
    }

    static func dialogTitle(site: String) -> String {
        String(localized: "Clear cookies and storage for \(site)?")
    }

    static func dialogMessage(site: String) -> String {
        String(localized: """
            Removes cookies and storage for \(site) from the shared browser profile. This applies to every project's tabs, \
            not just this one. Other sites are not touched.
            """)
    }

    static let confirmTitle = String(localized: "Clear cookies and storage")
}

/// The result of one clear, shown inline under the toolbar until dismissed or the next clear.
@MainActor @Observable
final class BrowserSiteClearModel {
    enum Notice: Equatable {
        case cleared(site: String)
        case failed(String)
    }

    private(set) var isClearing = false
    private(set) var notice: Notice?

    func clear(site: String, using action: @MainActor () async throws -> Void) async {
        guard !isClearing else { return }
        isClearing = true
        notice = nil
        defer { isClearing = false }
        do {
            try await action()
            notice = .cleared(site: site)
        } catch {
            notice = .failed(ErrorMessage.text(for: error))
        }
    }

    func dismissNotice() { notice = nil }
}
