import Foundation
import Sparkle

/// Beta updates (#1274, ADR 0041): Settings > General "Get beta updates" (off by default, this Mac's `UserDefaults`)
/// points Sparkle at the beta feed baked in the Info.plist (`PercolatorBetaFeedURL`), which the redirect sends to the
/// newest release, prereleases included. Off, Sparkle keeps `SUFeedURL`; a beta installed stays until a higher stable
/// build (Sparkle never downgrades).
enum UpdateChannel {
    static let storageKey = "PercolatorBetaUpdates"
    static let betaFeedKey = "PercolatorBetaFeedURL"

    /// The baked beta feed, only when it is an https URL with a host (Debug bakes none).
    static func betaFeedURL(info: [String: Any]?) -> String? {
        guard let feed = info?[betaFeedKey] as? String,
              let url = URL(string: feed),
              url.scheme?.lowercased() == "https",
              url.host()?.isEmpty == false
        else { return nil }
        return feed
    }

    static func isOptedIn(_ defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: storageKey)
    }

    /// The feed for the next check: the beta feed while opted in, else nil (Sparkle reads `SUFeedURL`).
    static func feedURL(betaFeed: String?, defaults: UserDefaults) -> String? {
        guard let betaFeed, isOptedIn(defaults) else { return nil }
        return betaFeed
    }
}

/// Sparkle asks for the feed before every check, so a toggle applies from the next one.
final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    private let betaFeed: String?
    private let defaults: UserDefaults

    init(betaFeed: String?, defaults: UserDefaults = .standard) {
        self.betaFeed = betaFeed
        self.defaults = defaults
    }

    func feedURLStringForChecks() -> String? {
        UpdateChannel.feedURL(betaFeed: betaFeed, defaults: defaults)
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        feedURLStringForChecks()
    }
}
