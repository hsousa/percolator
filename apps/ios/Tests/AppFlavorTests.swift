import Foundation
import PercolatorClient
import Testing
@testable import PercolatorCompanion

/// The flavor comes from the bundle's Info.plist (build settings in `Config/PercolatorCompanion.xcconfig`), never from Swift: a Debug app must never open the
/// Release App Group or keychain group.
@Suite(.timeLimit(.minutes(1))) struct AppFlavorTests {
    static var debugInfo: [String: Any] {
        [
            "PercolatorBuild": "Debug",
            "PercolatorAppGroup": "group.com.butitworks.percolator.ios.debug",
            "PercolatorKeychainAccessGroup": "THP5S299RN.com.butitworks.percolator.ios.debug",
            "PercolatorURLScheme": "percolator-dev",
            "PercolatorMacAppName": "Percolator Dev",
        ]
    }

    @Test func readsEveryKey() throws {
        let flavor = try AppFlavor(info: Self.debugInfo)
        #expect(flavor == AppFlavor(
            build: .debug, appGroup: "group.com.butitworks.percolator.ios.debug",
            keychainAccessGroup: "THP5S299RN.com.butitworks.percolator.ios.debug", urlScheme: "percolator-dev",
            macAppName: "Percolator Dev"))
    }

    @Test func releaseBuild() throws {
        var info = Self.debugInfo
        info["PercolatorBuild"] = "Release"
        #expect(try AppFlavor(info: info).build == .release)
    }

    @Test(arguments: ["PercolatorBuild", "PercolatorAppGroup", "PercolatorKeychainAccessGroup", "PercolatorURLScheme", "PercolatorMacAppName"])
    func aMissingKeyThrows(key: String) {
        var info = Self.debugInfo
        info[key] = nil
        #expect(throws: AppFlavor.Missing(key: key)) { try AppFlavor(info: info) }
    }

    /// An empty value is an unexpanded or unset build setting (e.g. no team, so no `AppIdentifierPrefix`).
    @Test(arguments: ["PercolatorAppGroup", "PercolatorURLScheme"])
    func anEmptyValueThrows(key: String) {
        var info = Self.debugInfo
        info[key] = ""
        #expect(throws: AppFlavor.Missing(key: key)) { try AppFlavor(info: info) }
    }

    /// `$(AppIdentifierPrefix)` unexpanded leaves the keychain group as the bare app id: it must carry a team prefix.
    @Test func aKeychainGroupWithoutTeamPrefixThrows() {
        var info = Self.debugInfo
        info["PercolatorKeychainAccessGroup"] = "com.butitworks.percolator.ios.debug"
        #expect(throws: AppFlavor.Missing(key: "PercolatorKeychainAccessGroup")) { try AppFlavor(info: info) }
    }

    @Test func anUnknownBuildThrows() {
        var info = Self.debugInfo
        info["PercolatorBuild"] = "Profile"
        #expect(throws: AppFlavor.Missing(key: "PercolatorBuild")) { try AppFlavor(info: info) }
    }

    @Test func aNonStringValueThrows() {
        var info = Self.debugInfo
        info["PercolatorURLScheme"] = 7
        #expect(throws: AppFlavor.Missing(key: "PercolatorURLScheme")) { try AppFlavor(info: info) }
    }
}

/// The real Debug app hosting these tests: its Info.plist and entitlements agree with `Config/PercolatorCompanion.xcconfig`'s Debug flavor.
@Suite(.timeLimit(.minutes(1))) struct HostedFlavorTests {
    @Test func theHostIsTheDebugFlavor() throws {
        let flavor = try AppFlavor.current()
        #expect(flavor.build == .debug)
        #expect(flavor.appGroup == "group.com.butitworks.percolator.ios.debug")
        #expect(flavor.keychainAccessGroup.hasSuffix(".com.butitworks.percolator.ios.debug"))
        #expect(flavor.urlScheme == "percolator-dev")
        #expect(flavor.macAppName == "Percolator Dev")
        #expect(Bundle.main.bundleIdentifier == "com.butitworks.percolator.ios.debug")
    }

    @Test func theURLSchemeIsRegistered() throws {
        let types = try #require(Bundle.main.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(schemes == [try AppFlavor.current().urlScheme])
    }

    /// The App Group entitlement is wired: the container exists (else `HostStorage.appGroup` throws at launch).
    @Test func theAppGroupContainerIsAvailable() throws {
        let flavor = try AppFlavor.current()
        #expect(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: flavor.appGroup) != nil)
        _ = try HostStorage.appGroup(flavor.appGroup, keychainAccessGroup: flavor.keychainAccessGroup)
    }

    /// The keychain access group entitlement is wired: an item round-trips in that group.
    @Test func theKeychainAccessGroupIsUsable() throws {
        let flavor = try AppFlavor.current()
        let store = KeychainSecretStore(service: "com.butitworks.percolator.tests.\(UUID().uuidString)", accessGroup: flavor.keychainAccessGroup)
        defer { try? store.delete("probe") }
        try store.set(Data("x".utf8), for: "probe")
        #expect(try store.get("probe") == Data("x".utf8))
    }
}
