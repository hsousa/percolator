import Foundation
import PercolatorClient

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
