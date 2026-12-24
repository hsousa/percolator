import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// Settings rows for simulator services (#1323): host defaults and project overrides.
@Suite(.timeLimit(.minutes(1))) struct SimulatorServicesPresentationTests {
    typealias Service = SimulatorServicesState.Service

    private static func service(
        _ id: String, running: Bool, source: SimulatorServicesState.Source = .builtIn, memoryMB: Int? = nil,
        global: Bool? = nil, shared: Bool? = nil, notInRuntime: [String]? = nil
    ) -> Service {
        Service(
            id: id, name: id.capitalized, effect: "\(id) stops", memoryMB: memoryMB, running: running, source: source,
            notInRuntime: notInRuntime, global: global, shared: shared)
    }

    // MARK: Host

    @Test func anOlderHostHidesTheList() {
        #expect(SimulatorServicesPresentation.hostGroups(nil) == nil)
        #expect(SimulatorServicesPresentation.hostGroups([]) == nil)
    }

    @Test func hostRowsGroupSubgroupsInTableOrderWithOriginAndReset() throws {
        let groups = try #require(SimulatorServicesPresentation.hostGroups([
            Self.service("siri", running: false, source: .global, memoryMB: 40, global: false),
            Self.service("siri.models", running: false, source: .global),
            Self.service("siri.intelligence", running: true, source: .global, global: true),
            Self.service("icloud", running: false),
            Self.service("icloud.drive", running: false),
            Self.service("orphan.sub", running: true),
        ]))
        #expect(groups.map(\.id) == ["siri", "icloud", "orphan.sub"])
        let siri = try #require(groups.first)
        #expect(siri.subgroups.map(\.id) == ["siri.models", "siri.intelligence"])
        #expect(siri.row.origin == "Changed on this host" && siri.row.canReset && !siri.row.running && !siri.row.isSubgroup)
        #expect(siri.row.memory == "Saves about 40 MB when off")
        #expect(siri.row.inherited == nil && siri.row.suggestions.isEmpty && siri.row.drift == nil)
        // Only a changed value says so: a subgroup nobody set and the defaults say nothing; one set has its own Reset.
        #expect(siri.subgroups[0].origin == nil && !siri.subgroups[0].canReset && siri.subgroups[0].isSubgroup)
        #expect(siri.subgroups[1].origin == "Changed on this host" && siri.subgroups[1].canReset)
        #expect(groups[1].row.origin == nil && !groups[1].row.canReset && groups[1].row.memory == nil)
        #expect(groups[1].row.facts.isEmpty && groups[1].subgroups.map(\.origin) == [nil])
        // A subgroup whose group isn't listed stands alone.
        #expect(groups[2].row.isSubgroup == false && groups[2].subgroups.isEmpty)
        #expect(siri.row.accessibilityID == "sim-service-siri")
    }

    @Test func aHostGroupToggleCoversItsParts() throws {
        let groups = try #require(SimulatorServicesPresentation.hostGroups([
            Self.service("siri", running: false, source: .global, global: false),
            Self.service("siri.models", running: false, source: .global, global: false),
            Self.service("siri.intelligence", running: false, source: .global),
        ]))
        let on = SimulatorServicesPresentation.hostWrites("siri", running: true, in: groups)
        #expect(on.map(\.key) == ["simulators.services.siri", "simulators.services.siri.models"])
        #expect(on.map(\.value) == [.bool(true), .unset])
        let part = SimulatorServicesPresentation.hostWrites("siri.models", running: true, in: groups)
        #expect(part.map(\.key) == ["simulators.services.siri.models"] && part.map(\.value) == [.bool(true)])
        let reset = SimulatorServicesPresentation.hostReset("siri", in: groups)
        #expect(reset.map(\.key) == ["simulators.services.siri", "simulators.services.siri.models"])
        #expect(reset.allSatisfy { $0.value == .unset })
    }

    @Test func savingsSwitchToGigabytesFrom1024MB() {
        #expect(SimulatorServicesPresentation.savings(40) == "Saves about 40 MB when off")
        #expect(SimulatorServicesPresentation.savings(500) == "Saves about 500 MB when off")
        let tenths = (2.5).formatted(.number.precision(.fractionLength(0...1)))
        #expect(SimulatorServicesPresentation.savings(2600) == "Saves about \(tenths) GB when off")
        #expect(SimulatorServicesPresentation.savings(3072) == "Saves about 3 GB when off")
    }

    @Test func partsShowWhileAnyOfTheGroupRuns() throws {
        let groups = try #require(SimulatorServicesPresentation.hostGroups([
            Self.service("siri", running: false), Self.service("siri.models", running: false),
            Self.service("health", running: false), Self.service("health.home", running: true),
            Self.service("icloud", running: true), Self.service("icloud.drive", running: false),
        ]))
        #expect(groups.map(\.showsParts) == [false, true, true])
    }

    // MARK: Project

    @Test func projectRowsShowTheOverrideBesideTheInheritedValue() throws {
        let host = [
            Self.service("siri", running: false, source: .global, global: false),
            Self.service("siri.models", running: false, source: .global),
            Self.service("icloud", running: false),
            Self.service("photos", running: true),
        ]
        let state = SimulatorServicesState(
            services: [
                Self.service("siri", running: true, source: .shared, global: false, shared: true),
                Self.service("siri.models", running: true, source: .shared),
                Self.service("icloud", running: false, notInRuntime: ["com.apple.a", "com.apple.b"]),
                Self.service("photos", running: false, source: .local),
            ],
            suggestions: [SimulatorServicesState.Suggestion(id: "icloud", entitlement: "com.apple.developer.icloud-services", file: "App/App.entitlements")])
        let groups = SimulatorServicesPresentation.projectGroups(state, host: host)
        let siri = try #require(groups.first { $0.id == "siri" })
        #expect(siri.row.running && siri.row.origin == "Set by this project" && siri.row.canReset)
        #expect(siri.row.inherited == "Host: Off")
        #expect(siri.subgroups[0].origin == nil && !siri.subgroups[0].canReset && siri.subgroups[0].inherited == nil)
        let icloud = try #require(groups.first { $0.id == "icloud" })
        #expect(icloud.row.origin == nil && !icloud.row.canReset && icloud.row.inherited == nil)
        #expect(icloud.row.suggestions == ["com.apple.developer.icloud-services in App/App.entitlements"])
        #expect(icloud.row.drift == "2 of its jobs aren't in this simulator runtime")
        let photos = try #require(groups.first { $0.id == "photos" })
        #expect(photos.row.localWins && photos.row.origin == "Set by this checkout's .percolator.local.json" && !photos.row.canReset)
        #expect(photos.row.inherited == nil)
    }

    /// #1517: a service an entitlement turned on says which and where, once per group, and can be turned off, not reset.
    @Test func aServiceAnEntitlementTurnedOnSaysWhy() throws {
        let health = SimulatorServicesState.Entitlement(key: "com.apple.developer.healthkit", file: "App.entitlements")
        let icloud = SimulatorServicesState.Entitlement(key: "com.apple.developer.icloud-services", file: "App.entitlements")
        func service(_ id: String, _ entitlement: SimulatorServicesState.Entitlement?) -> SimulatorServicesState.Service {
            .init(id: id, name: id, effect: "e", running: true, source: .entitlement, entitlement: entitlement)
        }
        let state = SimulatorServicesState(services: [
            service("health", health), service("health.home", health), Self.service("icloud", running: false),
            service("icloud.cloudkit", icloud), service("maps", nil),
        ])
        let groups = SimulatorServicesPresentation.projectGroups(state, host: [Self.service("icloud.cloudkit", running: false)])
        #expect(groups[0].row.origin == "On for com.apple.developer.healthkit in App.entitlements")
        #expect(groups[0].subgroups[0].origin == nil)
        let cloudkit = groups[1].subgroups[0]
        #expect(cloudkit.facts == "On for com.apple.developer.icloud-services in App.entitlements" && !cloudkit.canReset)
        #expect(groups[1].showsParts)
        #expect(groups[2].row.origin == nil, "no entitlement sent: nothing to name")
        #expect(SimulatorServicesPresentation.projectChange("icloud.cloudkit", running: false, in: groups) == .init(set: ["icloud.cloudkit": false]))
    }

    @Test func factsJoinMemoryOriginAndInheritedValue() throws {
        let host = try #require(SimulatorServicesPresentation.hostGroups([
            Self.service("siri", running: false, source: .global, memoryMB: 40, global: false),
            Self.service("icloud", running: true),
        ]))
        #expect(host.map(\.row.facts) == ["Saves about 40 MB when off · Changed on this host", ""])
        let state = SimulatorServicesState(services: [Self.service("siri", running: true, source: .shared, memoryMB: 40, shared: true)])
        let project = SimulatorServicesPresentation.projectGroups(state, host: [Self.service("siri", running: false, source: .global, global: false)])
        #expect(project.map(\.row.facts) == ["Saves about 40 MB when off · Set by this project · Host: Off"])
    }

    @Test func withoutTheHostTableOnlyInheritingRowsKnowTheirInheritedValue() {
        let state = SimulatorServicesState(services: [
            Self.service("siri", running: false, source: .global, global: false),
            Self.service("icloud", running: true, source: .shared, shared: true),
            Self.service("maps", running: true, notInRuntime: ["one"]),
        ])
        let rows = SimulatorServicesPresentation.projectGroups(state, host: nil).map(\.row)
        #expect(rows.map(\.inherited) == [nil, nil, nil])
        #expect(rows.map(\.origin) == ["Set on this host", "Set by this project", nil])
        #expect(rows[2].drift == "1 of its jobs isn't in this simulator runtime")
    }

    @Test func aProjectGroupToggleOutranksPartsSetBelowIt() {
        let state = SimulatorServicesState(services: [
            Self.service("siri", running: false),
            Self.service("siri.models", running: false, source: .global, global: false),
            Self.service("siri.intelligence", running: false, source: .shared, shared: false),
        ])
        let groups = SimulatorServicesPresentation.projectGroups(state, host: nil)
        let on = SimulatorServicesPresentation.projectChange("siri", running: true, in: groups)
        #expect(on == .init(set: ["siri": true, "siri.models": true], unset: ["siri.intelligence"]))
        let off = SimulatorServicesPresentation.projectChange("siri", running: false, in: groups)
        #expect(off == .init(set: ["siri": false], unset: ["siri.intelligence"]))
        let reset = SimulatorServicesPresentation.projectChange("siri", running: nil, in: groups)
        #expect(reset == .init(unset: ["siri", "siri.intelligence"]))
        let part = SimulatorServicesPresentation.projectChange("siri.models", running: true, in: groups)
        #expect(part == .init(set: ["siri.models": true]))
    }

    @Test func appliesSaysWhichBootedSimulatorsRestart() {
        let device = { (name: String, pending: Bool) in SimulatorServicesState.Device(udid: name, name: name, booted: true, rebootPending: pending) }
        #expect(SimulatorServicesPresentation.projectApplies(SimulatorServicesState(services: [])) == nil)
        #expect(SimulatorServicesPresentation.projectApplies(SimulatorServicesState(services: [], changed: ["siri"]))
            == "Applies the next time this project's simulators boot.")
        #expect(SimulatorServicesPresentation.projectApplies(
            SimulatorServicesState(services: [], devices: [device("iPhone", true), device("iPad", false)], changed: ["siri"]))
            == "iPhone restarts with the change once nothing uses it.")
        #expect(SimulatorServicesPresentation.projectApplies(
            SimulatorServicesState(services: [], devices: [device("iPhone", true), device("iPad", true)], changed: ["siri"]))
            == "iPhone and iPad restart with the change once nothing uses them.")
    }

    /// #1363: services turned on in a booted simulator start right away; a restart still wins when one is pending.
    @Test func projectAppliesSaysWhatStartedNow() {
        let started = { (name: String) in
            SimulatorServicesState.Device(udid: name, name: name, booted: true, rebootPending: false, started: ["com.apple.cloudd"], startsAtNextBoot: [])
        }
        #expect(SimulatorServicesPresentation.projectApplies(
            SimulatorServicesState(services: [], devices: [started("iPhone"), started("iPad")], changed: ["icloud"]))
            == "Started now on iPhone and iPad.")
        // A shut-down one isn't left out.
        let off = SimulatorServicesState.Device(udid: "O", name: "iPad", booted: false, rebootPending: false)
        #expect(SimulatorServicesPresentation.projectApplies(
            SimulatorServicesState(services: [], devices: [started("iPhone"), off], changed: ["icloud"]))
            == "Started now on iPhone. Applies to the others the next time they boot.")
        let pending = SimulatorServicesState.Device(udid: "P", name: "iPod", booted: true, rebootPending: true, started: ["a"], startsAtNextBoot: ["b"])
        #expect(SimulatorServicesPresentation.projectApplies(
            SimulatorServicesState(services: [], devices: [started("iPhone"), pending], changed: ["icloud"]))
            == "iPod restarts with the change once nothing uses it.")
    }
}
