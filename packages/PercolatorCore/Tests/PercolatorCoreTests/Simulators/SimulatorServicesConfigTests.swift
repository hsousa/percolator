import Foundation
import PercolatorProtocol
import SlotsClient
import Testing
@testable import PercolatorCore

/// `simulators.services` (#1322, ADR 0045): merged per id over global -> shared -> local, not global-only, not
/// trust-gated; an unknown id or a non-bool value is dropped with an issue and the rest applies.
@Suite(.timeLimit(.minutes(1))) struct SimulatorServicesConfigTests {
    typealias Fixture = ConfigTests.Fixture

    private func settings(_ f: Fixture) -> SimulatorServiceSettings {
        SimulatorServiceSettings(layers: ConfigLoader(paths: f.paths).readLayers(repositoryRoot: f.repo))
    }

    @Test func idsMergeOneByOneAcrossTheLayersAndEachNamesItsLayer() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"simulators": {"services": {"icloud": true, "siri": true, "health": true}}}"#, to: f.global)
        try f.write(#"{"simulators": {"services": {"siri": false, "widgets": true}}}"#, to: f.repoFile)
        try f.write(#"{"simulators": {"services": {"health": false}}}"#, to: f.localFile)

        let resolved = settings(f)
        #expect(resolved.overrides == ["icloud": true, "siri": false, "health": false, "widgets": true])
        #expect(resolved.sources == ["icloud": .global, "siri": .shared, "health": .local, "widgets": .shared])
        let services = Dictionary(uniqueKeysWithValues: resolved.services(drift: nil).map { ($0.id, $0) })
        #expect(services["icloud"]?.running == true)
        #expect(services["icloud"]?.source == .global)
        // A subgroup nobody set follows its group, and its group's layer.
        #expect(services["icloud.cloudkit"]?.running == true)
        #expect(services["icloud.cloudkit"]?.source == .global)
        #expect(services["siri"]?.running == false)
        #expect(services["health"]?.source == .local)
        #expect(services["spotlight"]?.source == .builtIn)
        #expect(services["spotlight"]?.running == false)
        #expect(services["safari"]?.running == true)
        #expect(services["icloud"]?.memoryMB == 3000)
        // The merged config carries the same map.
        let config = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo).config
        #expect(config.simulatorServices == resolved.overrides)
    }

    // MARK: entitlements (#1517, ADR 0059)

    private static let icloud = SimulatorServicesState.Entitlement(key: "com.apple.developer.icloud-services", file: "App.entitlements")
    private static let health = SimulatorServicesState.Entitlement(key: "com.apple.developer.healthkit", file: "App.entitlements")

    private func entitled(_ f: Fixture, _ entitlements: [String: SimulatorServicesState.Entitlement]) -> SimulatorServiceSettings {
        SimulatorServiceSettings(layers: ConfigLoader(paths: f.paths).readLayers(repositoryRoot: f.repo), entitlements: entitlements)
    }

    @Test func anEntitlementTurnsItsServiceOnOverTheDefaultsAndSaysSo() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let resolved = entitled(f, ["icloud.cloudkit": Self.icloud, "health": Self.health, "nope": Self.health])
        #expect(resolved.overrides == ["icloud.cloudkit": true, "health": true])
        let services = Dictionary(uniqueKeysWithValues: resolved.services(drift: nil).map { ($0.id, $0) })
        // Only what it needs: the rest of its group stays off.
        #expect(services["icloud.cloudkit"]?.running == true && services["icloud.cloudkit"]?.source == .entitlement)
        #expect(services["icloud.cloudkit"]?.entitlement == Self.icloud)
        #expect(services["icloud"]?.running == false && services["icloud"]?.source == .builtIn && services["icloud"]?.entitlement == nil)
        #expect(services["icloud.drive"]?.running == false)
        // A whole group's parts follow it, and its reason.
        #expect(services["health.home"]?.running == true && services["health.home"]?.source == .entitlement)
        #expect(services["health.home"]?.entitlement == Self.health)
        #expect(resolved.global.isEmpty && resolved.shared.isEmpty)
    }

    /// Any layer's own value wins, on the service or on its group, the global one included.
    @Test(arguments: [#"{"icloud.cloudkit": false}"#, #"{"icloud": false}"#], ["global", "shared", "local"])
    func anExplicitOffWinsOverTheEntitlement(services: String, layer: String) throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let file = switch layer { case "global": f.global; case "shared": f.repoFile; default: f.localFile }
        try f.write(#"{"simulators": {"services": \#(services)}}"#, to: file)
        let resolved = entitled(f, ["icloud.cloudkit": Self.icloud])
        #expect(resolved.off == SlotsSimServices.defaultOff)
        let cloudkit = try #require(resolved.services(drift: nil).first { $0.id == "icloud.cloudkit" })
        #expect(!cloudkit.running && cloudkit.source.rawValue == layer && cloudkit.entitlement == nil)
    }

    @Test func aPartTurnedOffStaysOffInAGroupAnEntitlementTurnedOn() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"simulators": {"services": {"health.home": false}}}"#, to: f.repoFile)
        let resolved = entitled(f, ["health": Self.health, "health.home": Self.health])
        #expect(!resolved.off.contains("health") && resolved.off.contains("health.home"))
    }

    @Test func noLayerMeansTheBuiltInDefaults() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let resolved = settings(f)
        #expect(resolved.overrides.isEmpty)
        #expect(resolved.off == SlotsSimServices.defaultOff)
        #expect(resolved.services(drift: nil).allSatisfy { $0.source == .builtIn })
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo).config.simulatorServices.isEmpty)
    }

    @Test func aRepoLayerMaySetItWithoutTrustAndWithoutAnIssue() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        // A gated item next to it: the gate isn't honoured, the services still apply.
        try f.write(#"{"env": {"X": "1"}, "simulators": {"services": {"icloud": true}}}"#, to: f.repoFile)
        let result = ConfigLoader(paths: f.paths).loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(!result.trust.shared.honoured)
        #expect(result.config.simulatorServices == ["icloud": true])
        #expect(!result.issues.contains { $0.message.contains("simulators") })
    }

    @Test func brokenEntriesAreIssuesAndTheRestApplies() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"simulators": {"services": {"icloud": true, "icloud.typo": false, "siri": "yes", "health": 1}}}"#, to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.simulatorServices == ["icloud": true])
        #expect(issues.map(\.file) == Array(repeating: f.repoFile.path, count: 3))
        #expect(issues[0].message == #""simulators.services.health" isn't true or false; ignored"#)
        #expect(issues[1].message.hasPrefix(#""simulators.services.icloud.typo" isn't a service id (widgets, "#))
        #expect(issues[2].message == #""simulators.services.siri" isn't true or false; ignored"#)
    }

    @Test func aServicesValueThatIsntAMapIsOneIssue() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"simulators": {"services": ["icloud"]}, "agent": {"model": "m"}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(config.simulatorServices.isEmpty)
        #expect(config.agentModel == "m")
        #expect(issues.map(\.message) == [#""simulators.services" isn't a map of service ids to true or false; ignored"#])
    }

    /// #1612.
    @Test func aMuteDuringTestsThatIsntABoolIsAnIssueAndTheRestApplies() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"simulators": {"muteDuringTests": "no", "services": {"siri": true}}}"#, to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.simulatorsMuteDuringTests && config.simulatorServices == ["siri": true])
        #expect(issues.map(\.message) == [ConfigLoader.muteDuringTestsInvalid] && issues.first?.file == f.repoFile.path)
    }

    @Test func anUnknownKeyUnderSimulatorsIsReported() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"simulators": {"servics": {}}}"#, to: f.repoFile)
        let (_, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues == [ConfigIssue(file: f.repoFile.path, message: #"Unknown key "simulators.servics""#)])
    }

    @Test func changedIdsFollowTableOrder() {
        let before = SlotsSimServices.defaultOff
        let after = SlotsSimServices.offList(overrides: ["icloud": true, "storekit": false])
        // icloud and its subgroups now run, storekit now stops.
        #expect(SimulatorServiceSettings.changed(from: before, to: after)
            == ["icloud", "icloud.cloudkit", "icloud.drive", "icloud.keychain", "storekit"])
        #expect(SimulatorServiceSettings.changed(from: before, to: before).isEmpty)
    }

    @Test func driftNamesALabelOnlyOnTheServicesThatListIt() {
        let services = SimulatorServiceSettings().services(drift: ["com.apple.chronod", "com.apple.cloudd"])
        let byID = Dictionary(uniqueKeysWithValues: services.map { ($0.id, $0) })
        #expect(byID["widgets.widgetkit"]?.notInRuntime == ["com.apple.chronod"])
        #expect(byID["icloud.cloudkit"]?.notInRuntime == ["com.apple.cloudd"])
        #expect(byID["icloud.drive"]?.notInRuntime == ["com.apple.cloudd"])
        #expect(byID["widgets"]?.notInRuntime == nil)
        #expect(SimulatorServiceSettings().services(drift: nil).allSatisfy { $0.notInRuntime == nil })
    }
}
