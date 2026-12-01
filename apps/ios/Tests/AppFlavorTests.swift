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
            "PercolatorPushRelay": "https://push.butitworks.com",
            "PercolatorPushTopic": "com.butitworks.percolator.ios.debug",
        ]
    }

    @Test func readsEveryKey() throws {
        let flavor = try AppFlavor(info: Self.debugInfo)
        #expect(flavor == AppFlavor(
            build: .debug, appGroup: "group.com.butitworks.percolator.ios.debug",
            keychainAccessGroup: "THP5S299RN.com.butitworks.percolator.ios.debug", urlScheme: "percolator-dev",
            macAppName: "Percolator Dev", pushRelay: "https://push.butitworks.com", pushTopic: "com.butitworks.percolator.ios.debug"))
    }

    /// Debug registers at the relay for APNs' sandbox, Release for production, each on its own bundle id.
    @Test func releaseBuild() throws {
        #expect(try AppFlavor(info: Self.debugInfo).pushTarget == .init(
            relay: "https://push.butitworks.com", topic: "com.butitworks.percolator.ios.debug", sandbox: true))
        var info = Self.debugInfo
        info["PercolatorBuild"] = "Release"
        info["PercolatorPushTopic"] = "com.butitworks.percolator.ios"
        let release = try AppFlavor(info: info)
        #expect(release.build == .release)
        #expect(release.pushTarget == .init(relay: "https://push.butitworks.com", topic: "com.butitworks.percolator.ios", sandbox: false))
    }

    /// The relay setting is canonicalized; anything but an https origin (an unexpanded `https:` cut by `//`) throws.
    @Test func thePushRelayMustBeAnHTTPSOrigin() throws {
        var info = Self.debugInfo
        info["PercolatorPushRelay"] = "HTTPS://Relay.example:443/"
        #expect(try AppFlavor(info: info).pushRelay == "https://relay.example")
        for bad in ["https:", "http://relay.example", "https://relay.example/path"] {
            info["PercolatorPushRelay"] = bad
            #expect(throws: AppFlavor.Missing(key: "PercolatorPushRelay")) { try AppFlavor(info: info) }
        }
    }

    @Test(arguments: [
        "PercolatorBuild", "PercolatorAppGroup", "PercolatorKeychainAccessGroup", "PercolatorURLScheme", "PercolatorMacAppName",
        "PercolatorPushRelay", "PercolatorPushTopic",
    ])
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

/// The real Debug app hosting these tests: its Info.plist and entitlements agree with `Config/Flavor.xcconfig`'s Debug flavor.
@Suite(.timeLimit(.minutes(1))) struct HostedFlavorTests {
    @Test func theHostIsTheDebugFlavor() throws {
        let flavor = try AppFlavor.current()
        #expect(flavor.build == .debug)
        #expect(flavor.appGroup == "group.com.butitworks.percolator.ios.debug")
        #expect(flavor.keychainAccessGroup.hasSuffix(".com.butitworks.percolator.ios.debug"))
        #expect(flavor.urlScheme == "percolator-dev")
        #expect(flavor.macAppName == "Percolator Dev")
        #expect(Bundle.main.bundleIdentifier == "com.butitworks.percolator.ios.debug")
        #expect(flavor.pushTarget == .init(relay: "https://push.butitworks.com", topic: "com.butitworks.percolator.ios.debug", sandbox: true))
    }

    @Test func theURLSchemeIsRegistered() throws {
        let types = try #require(Bundle.main.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(schemes == [try AppFlavor.current().urlScheme])
    }

    /// #1129: the notification service extension ships inside the app with the same flavor (its own Info.plist keys).
    @Test func theNotificationExtensionIsEmbeddedWithTheAppsFlavor() throws {
        let url = try #require(Bundle.main.builtInPlugInsURL?.appending(path: "PercolatorNotify.appex"))
        let notify = try #require(Bundle(url: url))
        #expect(notify.bundleIdentifier == "com.butitworks.percolator.ios.debug.notify")
        #expect(try AppFlavor.current(bundle: notify) == AppFlavor.current())
        let point = (notify.infoDictionary?["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String
        #expect(point == "com.apple.usernotifications.service")
    }

    /// #1129: the silent `/clear` push wakes the app.
    @Test func remoteNotificationsWakeTheApp() {
        #expect((Bundle.main.infoDictionary?["UIBackgroundModes"] as? [String])?.contains("remote-notification") == true)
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
