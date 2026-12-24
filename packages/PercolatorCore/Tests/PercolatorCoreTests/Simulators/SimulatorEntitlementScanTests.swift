import Foundation
import PercolatorProtocol
import SlotsClient
import Testing
@testable import PercolatorCore

/// What the checkout's `*.entitlements` turn on (#1517, ADR 0059) and suggest keeping (#1322, only ids that are off).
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

        let found = SimulatorEntitlementScan.suggestions(SimulatorEntitlementScan.scan(checkout: temp.url), off: SlotsSimServices.defaultOff)
        // #1365: through the feature table, in its order, naming the feature; CloudKit needs its subgroup, not all of iCloud.
        #expect(found.map { "\($0.file) \($0.id) \($0.entitlement) \($0.feature ?? "-")" } == [
            "App/App.entitlements health com.apple.developer.healthkit healthkit",
            "App/App.entitlements health.home com.apple.developer.homekit homekit",
            "App/App.entitlements icloud.cloudkit com.apple.developer.icloud-services cloudkit",
            "App/App.entitlements connectivity.carplay com.apple.developer.carplay-audio -",
            "Widget/Widget.entitlements family.screentime com.apple.developer.family-controls screentime",
        ])
    }

    /// The home folder or one above it as a project: never walked (Desktop, Documents and Downloads ask for permission).
    @Test func theHomeFolderIsNeverWalked() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let home = temp.url.appending(path: "home", directoryHint: .isDirectory)
        try write(try plist(["com.apple.developer.healthkit": true]), "App/App.entitlements", in: home)
        #expect(SimulatorEntitlementScan.scan(checkout: home, home: home).files.isEmpty)
        #expect(SimulatorEntitlementScan.scan(checkout: temp.url, home: home).files.isEmpty)
        #expect(SimulatorEntitlementScan.scan(checkout: home.appending(path: "App"), home: home).files.count == 1)
    }

    /// #1365: every entitlement the feature table lists suggests that feature's services, and nothing else does.
    @Test func everyFeatureEntitlementSuggestsItsServices() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        for feature in SlotsSimServices.features where !feature.entitlements.isEmpty {
            for key in feature.entitlements {
                let name = key.hasSuffix("-") ? key + "x" : key
                try write(try plist([name: true]), "\(feature.id)/\(name).entitlements", in: temp.url)
                let found = SimulatorEntitlementScan.suggestions(SimulatorEntitlementScan.scan(checkout: temp.url.appending(path: feature.id)), off: SlotsSimServices.ids)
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

        let found = SimulatorEntitlementScan.suggestions(SimulatorEntitlementScan.scan(checkout: temp.url), off: SlotsSimServices.defaultOff)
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
        #expect(SimulatorEntitlementScan.suggestions(SimulatorEntitlementScan.scan(checkout: temp.url), off: off).isEmpty)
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

        #expect(SimulatorEntitlementScan.suggestions(SimulatorEntitlementScan.scan(checkout: temp.url), off: SlotsSimServices.defaultOff).isEmpty)
    }

    @Test func noEntitlementsNoSuggestions() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        #expect(SimulatorEntitlementScan.suggestions(SimulatorEntitlementScan.scan(checkout: temp.url), off: SlotsSimServices.defaultOff).isEmpty)
        #expect(SimulatorEntitlementScan.suggestions(SimulatorEntitlementScan.scan(checkout: temp.url.appending(path: "gone")), off: SlotsSimServices.defaultOff).isEmpty)
    }

    // MARK: turned on (#1517, ADR 0059)

    /// Every verified feature's services, each by its own subgroup, from the first file; push, CarPlay and App Clips only suggest.
    @Test func verifiedEntitlementsTurnTheirServicesOn() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        try write(try plist([
            "com.apple.developer.icloud-services": ["CloudKit"], "aps-environment": "development",
            "com.apple.developer.carplay-audio": true, "com.apple.developer.on-demand-install-capable": true,
            "com.apple.developer.siri": false,
        ]), "App/App.entitlements", in: temp.url)
        try write(try plist([
            "com.apple.developer.icloud-services": ["CloudKit"], "com.apple.developer.healthkit": true,
        ]), "Widget/Widget.entitlements", in: temp.url)
        let found = SimulatorEntitlementScan.scan(checkout: temp.url)
        #expect(found.turnedOn == [
            "icloud.cloudkit": .init(key: "com.apple.developer.icloud-services", file: "App/App.entitlements"),
            "health": .init(key: "com.apple.developer.healthkit", file: "Widget/Widget.entitlements"),
        ])
        let off = SlotsSimServices.offList(overrides: found.turnedOn.mapValues { _ in true })
        #expect(Set(SimulatorEntitlementScan.suggestions(found, off: off).map(\.id)) == ["connectivity.push", "connectivity.carplay", "apps.clips"])
    }

    @Test func theKnownLookFollowsChangesRemovalsAndReturnsButFindsNoNewFile() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let icloud = try plist(["com.apple.developer.icloud-services": ["CloudKit"]])
        let entitlements = SimulatorEntitlements()
        func on(_ look: SimulatorEntitlements.Look) -> Set<String> { Set(entitlements.found(in: temp.url, look: look).turnedOn.keys) }
        try write(icloud, "App.entitlements", in: temp.url)
        #expect(on(.known) == ["icloud.cloudkit"], "never scanned: a full scan")
        // Changed.
        try write(try plist(["com.apple.developer.homekit": true]), "App.entitlements", in: temp.url)
        #expect(on(.known) == ["health.home"])
        // Unreadable, gone (a branch switch), then back.
        try write(Data("not a plist".utf8), "App.entitlements", in: temp.url)
        #expect(on(.known).isEmpty)
        try FileManager.default.removeItem(at: temp.url.appending(path: "App.entitlements"))
        #expect(on(.known).isEmpty)
        try write(icloud, "App.entitlements", in: temp.url)
        #expect(on(.known) == ["icloud.cloudkit"])
        // A link in its place is never followed.
        let outside = try TempDir()
        defer { outside.remove() }
        try write(icloud, "Real.entitlements", in: outside.url)
        try FileManager.default.removeItem(at: temp.url.appending(path: "App.entitlements"))
        try FileManager.default.createSymbolicLink(
            at: temp.url.appending(path: "App.entitlements"), withDestinationURL: outside.url.appending(path: "Real.entitlements"))
        #expect(on(.known).isEmpty)
        // A new file: only the next full scan, which the next known look builds on.
        try write(try plist(["com.apple.developer.healthkit": true]), "New.entitlements", in: temp.url)
        #expect(on(.known).isEmpty)
        #expect(on(.full) == ["health"])
        #expect(on(.known) == ["health"])
    }

    @Test func aForgottenCheckoutIsScannedAgain() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let entitlements = SimulatorEntitlements()
        #expect(entitlements.found(in: temp.url, look: .full).files.isEmpty)
        try write(try plist(["com.apple.developer.healthkit": true]), "New.entitlements", in: temp.url)
        entitlements.keep(only: [temp.url.canonicalized.path])
        #expect(entitlements.found(in: temp.url, look: .known).files.isEmpty)
        entitlements.keep(only: [])
        #expect(entitlements.found(in: temp.url, look: .known).files.count == 1)
    }
}
