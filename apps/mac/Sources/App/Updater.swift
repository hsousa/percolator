import Foundation
import Observation
import Sparkle

/// Sparkle's updater, started at launch when `UpdatePolicy` allows (Release with a feed and a key); otherwise there is
/// no controller and the app shows no "Check for Updates…". Sparkle's own UI and its automatic-check prompt are used.
@MainActor @Observable
final class Updater {
    @ObservationIgnored private let controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    /// Held here: Sparkle keeps its delegate weakly.
    @ObservationIgnored private let delegate: UpdaterDelegate?
    /// Whether this build has an updater (the menu item is shown only then).
    var isAvailable: Bool { controller != nil }
    /// Mirrors `SPUUpdater.canCheckForUpdates` (false while a check or an update is in progress).
    private(set) var canCheckForUpdates = false
    /// Whether Settings offers "Get beta updates" (#1274): an updater and a baked beta feed.
    let offersBetaUpdates: Bool

    init(
        info: [String: Any]? = Bundle.main.infoDictionary,
        options: LaunchOptions = LaunchOptions(),
        defaults: UserDefaults = .standard
    ) {
        guard UpdatePolicy.allowsUpdates(info: info, options: options) else {
            controller = nil
            delegate = nil
            offersBetaUpdates = false
            return
        }
        let betaFeed = UpdateChannel.betaFeedURL(info: info)
        let delegate = UpdaterDelegate(betaFeed: betaFeed, defaults: defaults)
        self.delegate = delegate
        offersBetaUpdates = betaFeed != nil
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: nil
        )
        self.controller = controller
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
            let value = change.newValue ?? false
            // KVO may fire off the main thread; the observed value is copied before the hop.
            Task { @MainActor in self?.canCheckForUpdates = value }
        }
    }

    /// The opt-in (`UpdateChannel.storageKey`, Settings' `@AppStorage`) changed: the delegate reads it at each check;
    /// Sparkle's schedule restarts so the next check comes from the new feed.
    func betaChannelChanged() {
        controller?.updater.resetUpdateCycle()
    }

    /// Sparkle's user-initiated check (its own window shows the result).
    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}
