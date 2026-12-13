import Foundation
import PercolatorProtocol
import SlotsClient
import Testing
@testable import PercolatorCore

/// The checkout's `*.entitlements` suggest services to keep (#1322): suggestions only, for ids that are off.
@Suite(.timeLimit(.minutes(1))) struct SimulatorEntitlementScanTests {
    private func plist(_ entries: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: entries, format: .xml, options: 0)
    }

    private func write(_ data: Data, _ path: String, in root: URL) throws {
        let file = root.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    @Test func entitlementsSuggestTheirServices() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        try write(try plist([
            "com.apple.developer.icloud-services": ["CloudKit"],
            "com.apple.developer.icloud-container-identifiers": ["iCloud.app"],
            "com.apple.developer.healthkit": true,
            "com.apple.developer.homekit": true,
            "com.apple.developer.carplay-audio": true,
            "com.apple.security.application-groups": ["group.app"],
        ]), "App/App.entitlements", in: temp.url)
        try write(try plist(["com.apple.developer.family-controls": true, "com.apple.developer.siri": false]), "Widget/Widget.entitlements", in: temp.url)

        let found = SimulatorEntitlementScan.suggestions(checkout: temp.url, off: SlotsSimServices.defaultOff)
        // #1365: through the feature table, in its order, naming the feature; CloudKit needs its subgroup, not all of iCloud.
        #expect(found.map { "\($0.file) \($0.id) \($0.entitlement) \($0.feature ?? "-")" } == [
            "App/App.entitlements health com.apple.developer.healthkit healthkit",
            "App/App.entitlements health.home com.apple.developer.homekit homekit",
            "App/App.entitlements icloud.cloudkit com.apple.developer.icloud-services cloudkit",
            "App/App.entitlements connectivity.carplay com.apple.developer.carplay-audio -",
            "Widget/Widget.entitlements family.screentime com.apple.developer.family-controls screentime",
        ])
    }

    /// #1365: every entitlement the feature table lists suggests that feature's services, and nothing else does.
    @Test func everyFeatureEntitlementSuggestsItsServices() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        for feature in SlotsSimServices.features where !feature.entitlements.isEmpty {
            for key in feature.entitlements {
                let name = key.hasSuffix("-") ? key + "x" : key
                try write(try plist([name: true]), "\(feature.id)/\(name).entitlements", in: temp.url)
                let found = SimulatorEntitlementScan.suggestions(checkout: temp.url.appending(path: feature.id), off: SlotsSimServices.ids)
                #expect(found.map(\.id) == feature.services, "\(key)")
                #expect(found.allSatisfy { $0.feature == feature.id && $0.entitlement == name }, "\(key)")
                try FileManager.default.removeItem(at: temp.url.appending(path: feature.id))
            }
        }
    }

    /// #1364: push and Wallet entitlements suggest the subgroups that joined the defaults; App Clips isn't a verified feature
    /// (#1365) but its entitlement still suggests its subgroup, naming no feature.
    @Test func pushAndWalletEntitlementsSuggestTheirSubgroups() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        try write(try plist([
            "aps-environment": "development",
            "com.apple.developer.in-app-payments": ["merchant.app"],
            "com.apple.developer.pass-type-identifiers": ["$(TeamIdentifierPrefix)*"],
        ]), "App/App.entitlements", in: temp.url)
        try write(try plist(["com.apple.developer.on-demand-install-capable": true]), "Clip/Clip.entitlements", in: temp.url)

        let found = SimulatorEntitlementScan.suggestions(checkout: temp.url, off: SlotsSimServices.defaultOff)
        #expect(found.map { "\($0.file) \($0.id) \($0.entitlement) \($0.feature ?? "-")" } == [
            "App/App.entitlements connectivity.push aps-environment push",
            "App/App.entitlements apps.wallet com.apple.developer.in-app-payments wallet",
            "Clip/Clip.entitlements apps.clips com.apple.developer.on-demand-install-capable -",
        ])
    }

    @Test func aServiceAlreadyRunningIsNotSuggested() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        try write(try plist(["com.apple.developer.icloud-services": ["CloudKit"]]), "App.entitlements", in: temp.url)
        let off = SlotsSimServices.offList(overrides: ["icloud": true])
        #expect(SimulatorEntitlementScan.suggestions(checkout: temp.url, off: off).isEmpty)
    }

    @Test func buildOutputHiddenFoldersLinksAndJunkAreSkipped() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let entitled = try plist(["com.apple.developer.healthkit": true])
        try write(entitled, "DerivedData/x/App.entitlements", in: temp.url)
        try write(entitled, "node_modules/pkg/App.entitlements", in: temp.url)
        try write(entitled, ".build/App.entitlements", in: temp.url)
        try write(Data("not a plist".utf8), "Broken.entitlements", in: temp.url)
        try write(Data(count: SimulatorEntitlementScan.maxFileBytes + 1), "Huge.entitlements", in: temp.url)
        let outside = try TempDir()
        defer { outside.remove() }
        try write(entitled, "Real.entitlements", in: outside.url)
        try FileManager.default.createSymbolicLink(at: temp.url.appending(path: "Linked.entitlements"), withDestinationURL: outside.url.appending(path: "Real.entitlements"))
        try FileManager.default.createSymbolicLink(at: temp.url.appending(path: "linkedFolder"), withDestinationURL: outside.url)

        #expect(SimulatorEntitlementScan.suggestions(checkout: temp.url, off: SlotsSimServices.defaultOff).isEmpty)
    }

    @Test func noEntitlementsNoSuggestions() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(SimulatorEntitlementScan.suggestions(checkout: temp.url, off: SlotsSimServices.defaultOff).isEmpty)
        #expect(SimulatorEntitlementScan.suggestions(checkout: temp.url.appending(path: "gone"), off: SlotsSimServices.defaultOff).isEmpty)
    }
}
