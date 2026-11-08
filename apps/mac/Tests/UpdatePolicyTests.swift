import Foundation
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct UpdatePolicyTests {
    private static let feed = "https://percolator.updates.butitworks.com/appcast.xml"
    private static let key = "pfIShU4dEXqPd5ObYNfDBiQWcXozk7estwzTnF9BamQ="

    private static func info(feed: String? = feed, key: String? = key) -> [String: Any] {
        var info: [String: Any] = ["CFBundleIdentifier": "com.butitworks.percolator"]
        info["SUFeedURL"] = feed
        info["SUPublicEDKey"] = key
        return info
    }

    private static func options(uiTesting: Bool = false, unitTesting: Bool = false) -> LaunchOptions {
        var options = LaunchOptions(arguments: ["Percolator"], environment: [:])
        options.isUITesting = uiTesting
        options.isUnitTesting = unitTesting
        return options
    }

    @Test func anHTTPSFeedAndAKeyAllowUpdates() {
        #expect(UpdatePolicy.allowsUpdates(info: Self.info(), options: Self.options()))
    }

    @Test(arguments: [nil, "", "http://percolator.updates.butitworks.com/appcast.xml", "not a url", "https://"])
    func aMissingOrNonHTTPSFeedDisablesUpdates(feed: String?) {
        #expect(!UpdatePolicy.allowsUpdates(info: Self.info(feed: feed), options: Self.options()))
    }

    @Test(arguments: [nil, "", "   "])
    func aMissingOrBlankKeyDisablesUpdates(key: String?) {
        #expect(!UpdatePolicy.allowsUpdates(info: Self.info(key: key), options: Self.options()))
    }

    @Test func aNonStringFeedOrKeyDisablesUpdates() {
        var info = Self.info()
        info["SUFeedURL"] = 42
        #expect(!UpdatePolicy.allowsUpdates(info: info, options: Self.options()))
        info = Self.info()
        info["SUPublicEDKey"] = ["key"]
        #expect(!UpdatePolicy.allowsUpdates(info: info, options: Self.options()))
    }

    @Test func uiTestsNeverRunTheUpdater() {
        #expect(!UpdatePolicy.allowsUpdates(info: Self.info(), options: Self.options(uiTesting: true)))
    }

    @Test func hostedUnitTestsNeverRunTheUpdater() {
        #expect(!UpdatePolicy.allowsUpdates(info: Self.info(), options: Self.options(unitTesting: true)))
    }

    @Test func noInfoDictionaryDisablesUpdates() {
        #expect(!UpdatePolicy.allowsUpdates(info: nil, options: Self.options()))
    }

    /// The Debug app hosting this run has an empty feed, so it would never start Sparkle even outside tests.
    @Test func thisDebugAppDoesNotRunTheUpdater() {
        let info = Bundle.main.infoDictionary
        #expect(info?["CFBundleIdentifier"] as? String == "com.butitworks.percolator.debug")
        let feed = info?["SUFeedURL"] as? String
        #expect(feed?.isEmpty ?? true)
        #expect(!UpdatePolicy.allowsUpdates(info: info, options: Self.options()))
    }
}
