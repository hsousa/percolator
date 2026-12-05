import Foundation
import Testing
@testable import Percolator_Dev

/// The beta opt-in (#1274, ADR 0041): Sparkle reads the beta feed only while the person opted in and the build bakes an
/// https beta feed; otherwise it keeps `SUFeedURL`.
@Suite(.timeLimit(.minutes(1))) struct UpdateChannelTests {
    private static let beta = "https://percolator.updates.butitworks.com/beta/appcast.xml"

    private static func info(beta: String? = beta) -> [String: Any] {
        var info: [String: Any] = ["SUFeedURL": "https://percolator.updates.butitworks.com/appcast.xml"]
        info[UpdateChannel.betaFeedKey] = beta
        return info
    }

    /// A suite of its own for `body` (tests run in parallel), its plist domain removed after.
    private static func withDefaults(optedIn: Bool?, _ body: (UserDefaults) -> Void) {
        let name = "UpdateChannelTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        if let optedIn { defaults.set(optedIn, forKey: UpdateChannel.storageKey) }
        body(defaults)
    }

    @Test func theBakedHTTPSBetaFeedIsRead() {
        #expect(UpdateChannel.betaFeedURL(info: Self.info()) == Self.beta)
    }

    @Test(arguments: [nil, "", "http://percolator.updates.butitworks.com/beta/appcast.xml", "not a url", "https://"])
    func aMissingOrNonHTTPSBetaFeedIsNone(beta: String?) {
        #expect(UpdateChannel.betaFeedURL(info: Self.info(beta: beta)) == nil)
        #expect(UpdateChannel.betaFeedURL(info: nil) == nil)
    }

    @Test func optedInReadsTheBetaFeed() {
        Self.withDefaults(optedIn: true) { defaults in
            #expect(UpdateChannel.feedURL(betaFeed: Self.beta, defaults: defaults) == Self.beta)
        }
    }

    @Test(arguments: [false, nil] as [Bool?])
    func notOptedInKeepsTheStableFeed(optedIn: Bool?) {
        Self.withDefaults(optedIn: optedIn) { defaults in
            #expect(UpdateChannel.feedURL(betaFeed: Self.beta, defaults: defaults) == nil)
            #expect(!UpdateChannel.isOptedIn(defaults))
        }
    }

    @Test func optedInWithoutABetaFeedKeepsTheStableFeed() {
        Self.withDefaults(optedIn: true) { defaults in
            #expect(UpdateChannel.feedURL(betaFeed: nil, defaults: defaults) == nil)
        }
    }

    @MainActor @Test func theDelegateAnswersFromTheDefaultsAtEachCheck() {
        Self.withDefaults(optedIn: false) { defaults in
            let delegate = UpdaterDelegate(betaFeed: Self.beta, defaults: defaults)
            #expect(delegate.feedURLStringForChecks() == nil)
            defaults.set(true, forKey: UpdateChannel.storageKey) // (as Settings' @AppStorage toggle writes it)
            #expect(delegate.feedURLStringForChecks() == Self.beta)
        }
    }

    @MainActor @Test func aBuildWithoutAnUpdaterOffersNoBetas() {
        var options = LaunchOptions(arguments: ["Percolator"], environment: [:])
        options.isUnitTesting = true
        let updater = Updater(info: Self.info(), options: options)
        #expect(!updater.offersBetaUpdates)
    }
}
