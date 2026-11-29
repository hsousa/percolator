import Foundation
import PercolatorClient
import Testing
@testable import PercolatorCompanion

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
        #expect(LaunchOptions(arguments: ["app", "-PercolatorScanLink"]).scanLink == nil)
    }

    /// #1076: the file the `+` menu's Files attaches without the system picker.
    @Test func theAttachFileIsTakenOnlyUnderUITesting() {
        let arguments = ["app", "-UITesting", "-PercolatorUITestAttachFile", "/tmp/a.png"]
        #expect(LaunchOptions(arguments: arguments).attachFile == URL(filePath: "/tmp/a.png"))
        #expect(LaunchOptions(arguments: ["app", "-PercolatorUITestAttachFile", "/tmp/a.png"]).attachFile == nil)
    }

    /// #433: the stand-in scanner's link, for recordings too (no `-UITesting` needed).
    @Test func theScanLinkIsTakenWithOrWithoutUITesting() {
        #expect(LaunchOptions(arguments: ["app", "-PercolatorScanLink", "percolator-dev://pair?x"]).scanLink == "percolator-dev://pair?x")
        let testing = LaunchOptions(arguments: ["app", "-UITesting", "-PercolatorScanLink", "percolator-dev://pair?y"])
        #expect(testing.scanLink == "percolator-dev://pair?y")
        #expect(testing.pairingLink == nil)
        #expect(LaunchOptions(arguments: ["app"]).scanLink == nil)
    }

    /// #433: the device name the person chose is kept per flavor (App Group defaults) and offered next time; a
    /// first launch offers the device model.
    @Test @MainActor func theDeviceNameIsRememberedElseTheModel() throws {
        let suite = "percolator-device-name-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let names = DeviceNameDefaults(defaults: defaults)
        #expect(names.name(fallback: "iPhone") == "iPhone")
        names.save("Kitchen iPad")
        #expect(DeviceNameDefaults(defaults: defaults).name(fallback: "iPhone") == "Kitchen iPad")
        names.save("   ")
        #expect(names.name(fallback: "iPhone") == "iPhone", "a blank name is never offered")
        let memory = DeviceNameDefaults(defaults: nil)
        memory.save("Test iPhone")
        #expect(memory.name(fallback: "iPhone") == "Test iPhone")
        #expect(DeviceNameDefaults(defaults: nil).name(fallback: "iPhone") == "iPhone", "-UITesting: nothing outlives the launch")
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
