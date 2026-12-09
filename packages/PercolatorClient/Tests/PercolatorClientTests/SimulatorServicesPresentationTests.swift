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
        #expect(siri.row.origin == "Set on this host" && siri.row.canReset && !siri.row.running && !siri.row.isSubgroup)
        #expect(siri.row.memory == "Saves about 40 MB when off")
        #expect(siri.row.inherited == nil && siri.row.suggestions.isEmpty && siri.row.drift == nil)
        // A subgroup nobody set follows its group; one set has its own Reset.
        #expect(siri.subgroups[0].origin == "Follows Siri" && !siri.subgroups[0].canReset && siri.subgroups[0].isSubgroup)
        #expect(siri.subgroups[1].origin == "Set on this host" && siri.subgroups[1].canReset)
        #expect(groups[1].row.origin == "Built-in default" && !groups[1].row.canReset && groups[1].row.memory == nil)
        #expect(groups[1].subgroups.map(\.origin) == ["Follows Icloud"])
        // A subgroup whose group isn't listed stands alone.
        #expect(groups[2].row.isSubgroup == false && groups[2].subgroups.isEmpty)
        #expect(siri.row.accessibilityID == "sim-service-siri")
    }

    @Test func hostWritesNameTheServiceKey() {
        let on = SimulatorServicesPresentation.hostWrite("health.home", running: true)
        #expect(on.key == "simulators.services.health.home" && on.value == .bool(true))
        let reset = SimulatorServicesPresentation.hostReset("siri")
        #expect(reset.key == "simulators.services.siri" && reset.value == .unset)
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
        #expect(siri.row.running && siri.row.origin == "This project" && siri.row.canReset)
        #expect(siri.row.inherited == "Off · host default")
        #expect(siri.subgroups[0].origin == "Follows Siri" && !siri.subgroups[0].canReset)
        #expect(siri.subgroups[0].inherited == "Off · host default")
        let icloud = try #require(groups.first { $0.id == "icloud" })
        #expect(icloud.row.origin == "Built-in default" && !icloud.row.canReset && icloud.row.inherited == "Off · built-in default")
        #expect(icloud.row.suggestions == ["com.apple.developer.icloud-services in App/App.entitlements"])
        #expect(icloud.row.drift == "2 of its jobs aren't in this simulator runtime")
        let photos = try #require(groups.first { $0.id == "photos" })
        #expect(photos.row.localWins && photos.row.origin == "This checkout's .percolator.local.json" && !photos.row.canReset)
        #expect(photos.row.inherited == "On · built-in default")
    }

    @Test func factsJoinMemoryOriginAndInheritedValue() throws {
        let host = try #require(SimulatorServicesPresentation.hostGroups([
            Self.service("siri", running: false, source: .global, memoryMB: 40, global: false),
            Self.service("icloud", running: true),
        ]))
        #expect(host.map(\.row.facts) == ["Saves about 40 MB when off · Set on this host", "Built-in default"])
        let state = SimulatorServicesState(services: [Self.service("siri", running: true, source: .shared, memoryMB: 40, shared: true)])
        let project = SimulatorServicesPresentation.projectGroups(state, host: [Self.service("siri", running: false, source: .global, global: false)])
        #expect(project.map(\.row.facts) == ["Saves about 40 MB when off · This project · Inherited: Off · host default"])
        #expect(project.first?.partsTitle == "Parts of Siri")
    }

    @Test func withoutTheHostTableOnlyInheritingRowsKnowTheirInheritedValue() {
        let state = SimulatorServicesState(services: [
            Self.service("siri", running: false, source: .global, global: false),
            Self.service("icloud", running: true, source: .shared, shared: true),
            Self.service("maps", running: true, notInRuntime: ["one"]),
        ])
        let rows = SimulatorServicesPresentation.projectGroups(state, host: nil).map(\.row)
        #expect(rows.map(\.inherited) == ["Off · host default", nil, "On · built-in default"])
        #expect(rows[0].origin == "Host default")
        #expect(rows[2].drift == "1 of its jobs isn't in this simulator runtime")
    }

    @Test func projectWritesSetOrRemoveTheSharedKey() {
        let keep = SimulatorServicesPresentation.projectWrite("siri", running: true)
        #expect(keep.set == ["siri": true] && keep.unset == nil)
        let reset = SimulatorServicesPresentation.projectWrite("siri", running: nil)
        #expect(reset.set == nil && reset.unset == ["siri"])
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
}
