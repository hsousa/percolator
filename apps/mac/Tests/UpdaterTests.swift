import Foundation
import Testing
@testable import Percolator_Dev

/// Only the disabled path: an enabled `Updater` would start Sparkle in the test host.
@MainActor @Suite(.timeLimit(.minutes(1))) struct UpdaterTests {
    private static let info: [String: Any] = [
        "CFBundleIdentifier": "com.butitworks.percolator",
        "SUFeedURL": "https://percolator.updates.butitworks.com/appcast.xml",
        "SUPublicEDKey": "pfIShU4dEXqPd5ObYNfDBiQWcXozk7estwzTnF9BamQ=",
    ]

    private static func options(unitTesting: Bool) -> LaunchOptions {
        var options = LaunchOptions(arguments: ["Percolator"], environment: [:])
        options.isUnitTesting = unitTesting
        return options
    }

    @Test func noInfoDictionaryHasNoUpdater() {
        let updater = Updater(info: nil, options: Self.options(unitTesting: false))
        #expect(!updater.isAvailable)
        #expect(!updater.canCheckForUpdates)
        updater.checkForUpdates()
        #expect(!updater.canCheckForUpdates)
    }

    @Test func hostedUnitTestsHaveNoUpdaterEvenWithAFeedAndAKey() {
        let updater = Updater(info: Self.info, options: Self.options(unitTesting: true))
        #expect(!updater.isAvailable)
        #expect(!updater.canCheckForUpdates)
        updater.checkForUpdates()
        #expect(!updater.isAvailable)
    }
}
