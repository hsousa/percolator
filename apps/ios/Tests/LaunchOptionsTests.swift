import Foundation
import PercolatorClient
import Testing
@testable import PercolatorIOS

/// UI-test launch arguments (#431): only under `-UITesting`, and the throwaway storage they select.
@Suite(.timeLimit(.minutes(1))) struct LaunchOptionsTests {
    @Test func noArgumentsMeansARealLaunch() {
        let options = LaunchOptions(arguments: ["app"])
        #expect(!options.isUITesting)
        #expect(options.pairingLink == nil)
    }

    @Test func uiTestingTakesThePairingLink() {
        let options = LaunchOptions(arguments: ["app", "-UITesting", "-PercolatorPairingLink", "percolator-dev://pair?x"])
        #expect(options.isUITesting)
        #expect(options.pairingLink == "percolator-dev://pair?x")
    }

    @Test func aPairingLinkWithoutUITestingIsIgnored() {
        #expect(LaunchOptions(arguments: ["app", "-PercolatorPairingLink", "percolator-dev://pair?x"]).pairingLink == nil)
    }

    @Test func aTrailingFlagWithoutValueIsIgnored() {
        #expect(LaunchOptions(arguments: ["app", "-UITesting", "-PercolatorPairingLink"]).pairingLink == nil)
    }

    /// Each launch gets its own empty registry in the app's temporary directory with in-memory secrets: never the
    /// App Group, never the keychain.
    @Test @MainActor func uiTestStorageIsFreshAndInMemory() throws {
        let first = try AppModel.uiTestStorage()
        let second = try AppModel.uiTestStorage()
        #expect(first.registryFile != second.registryFile)
        #expect(first.registryFile.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect(first.identityRecord == nil)
        #expect(first.secrets is InMemorySecretStore)
        #expect(first.makeRegistry().hosts.isEmpty)
    }
}
