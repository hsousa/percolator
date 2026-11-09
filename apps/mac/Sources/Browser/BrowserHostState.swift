import Foundation
import PercolatorClient
import PercolatorProtocol

/// The host chip of a remote host's browser tab (#259): the connection's current name; nothing for This Mac.
enum BrowserHostChip {
    static func label(ref: HostRef, name: String) -> String? {
        guard case .remote(let id) = ref else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }

    /// The page's host name for its failures ("on Studio"), read at failure time so a rename shows (nil on This Mac).
    static func pageHostName(ref: HostRef, name: @escaping @MainActor () -> String) -> @MainActor () -> String? {
        { label(ref: ref, name: name()) }
    }
}

/// What the banner over a remote tab's last rendered page says while its host reconnects; nil otherwise.
enum BrowserHostBanner {
    static func message(_ state: HostStateModel) -> String? {
        guard state.isReconnecting, case .offline(_, let name) = state else { return nil }
        return "\(name) is offline. Reconnecting…"
    }
}

/// The URL of a daemon-toolbar tab (#323 local host, #317 remote media: no `BrowserPage`), as the daemon keeps it.
enum BrowserDaemonTabURL {
    /// The tab's URL; nil when blank or unparseable.
    static func page(_ tab: BrowserTab?) -> URL? {
        guard let tab, !tab.url.isEmpty else { return nil }
        return URL(string: tab.url)
    }

    /// What Open in Default Browser hands THIS Mac: a web URL, except a remote host's loopback one (that is the host's
    /// localhost; a remote media tab holds no forward, so this Mac's browser would load this Mac's port): nil.
    static func external(_ tab: BrowserTab?, isRemote: Bool) -> URL? {
        guard let url = page(tab), BrowserURL.isWeb(url.absoluteString) else { return nil }
        return isRemote && BrowserURL.isLoopback(url.absoluteString) ? nil : url
    }
}
