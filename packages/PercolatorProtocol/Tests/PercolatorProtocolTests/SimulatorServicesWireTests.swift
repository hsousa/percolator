import Foundation
import Testing
@testable import PercolatorProtocol

/// Pins (#1322, ADR 0045): `simulator.services`, `simulatorServices`, `SimulatorDevice.servicesOff`. Added in 185.
@Suite(.timeLimit(.minutes(1))) struct SimulatorServicesWireTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    private func roundTrip(_ envelope: Envelope) throws -> Envelope {
        try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope))
    }

    @Test func servicesRequestGolden() throws {
        let request = Request.simulatorServices(SimulatorServicesParams(sessionID: session, set: ["push": true, "siri": false], unset: ["maps"]))
        #expect(request.method == "simulator.services")
        #expect(try json(.request(id: 7, request))
            == #"{"id":7,"method":"simulator.services","params":{"sessionID":"h:s","set":{"push":true,"siri":false},"unset":["maps"]},"type":"req"}"#)
        #expect(try roundTrip(.request(id: 7, request)) == .request(id: 7, request))
        // Both optional: omitted, not null.
        let bare = Request.simulatorServices(SimulatorServicesParams(sessionID: session))
        #expect(try json(.request(id: 8, bare)) == #"{"id":8,"method":"simulator.services","params":{"sessionID":"h:s"},"type":"req"}"#)
        #expect(try roundTrip(.request(id: 8, bare)) == .request(id: 8, bare))
        #expect(!ProtocolFeature.isSupported(method: "simulator.services", byPeer: 184))
        #expect(ProtocolFeature.isSupported(method: "simulator.services", byPeer: 185))
    }

    @Test func servicesResponseGolden() throws {
        let state = SimulatorServicesState(
            services: [SimulatorServicesState.Service(
                id: "push", name: "Push", effect: "No pushes", memoryMB: 12, running: false, source: .local, notInRuntime: ["com.apple.push"])],
            suggestions: [SimulatorServicesState.Suggestion(id: "push", entitlement: "aps-environment", file: "App.entitlements")],
            devices: [SimulatorServicesState.Device(udid: "U-1", name: "iPhone", booted: true, rebootPending: true)],
            changed: ["push"], written: ".percolator.json")
        let response = Response.simulatorServices(state)
        let expected = #"{"id":7,"ok":true,"result":{"kind":"simulatorServices","value":{"changed":["push"],"#
            + #""devices":[{"booted":true,"name":"iPhone","rebootPending":true,"udid":"U-1"}],"#
            + #""services":[{"effect":"No pushes","id":"push","memoryMB":12,"name":"Push","notInRuntime":["com.apple.push"],"running":false,"source":"local"}],"#
            + #""suggestions":[{"entitlement":"aps-environment","file":"App.entitlements","id":"push"}],"written":".percolator.json"}},"type":"res"}"#
        #expect(try json(.response(id: 7, response)) == expected)
        #expect(try roundTrip(.response(id: 7, response)) == .response(id: 7, response))
    }

    /// 193 (#1363): what a booted device started live, golden; an older daemon's device has neither field.
    @Test func deviceLiveStartGoldenAndOlderDevice() throws {
        let device = SimulatorServicesState.Device(
            udid: "U", name: "n", booted: true, rebootPending: true, started: ["com.apple.cloudd"], startsAtNextBoot: ["com.apple.bird"])
        let raw = String(decoding: try PercolatorJSON.encoder().encode(device), as: UTF8.self)
        #expect(raw == #"{"booted":true,"name":"n","rebootPending":true,"started":["com.apple.cloudd"],"startsAtNextBoot":["com.apple.bird"],"udid":"U"}"#)
        #expect(try PercolatorJSON.decoder().decode(SimulatorServicesState.Device.self, from: Data(raw.utf8)) == device)
        let older = try PercolatorJSON.decoder().decode(
            SimulatorServicesState.Device.self, from: Data(#"{"booted":true,"name":"n","rebootPending":false,"udid":"U"}"#.utf8))
        #expect(older.started == nil && older.startsAtNextBoot == nil)
    }

    /// 194 (#1365): `requires`, `features` and a suggestion's `feature`, golden; omitted when unset.
    @Test func featuresGolden() throws {
        let request = Request.simulatorServices(SimulatorServicesParams(sessionID: session, requires: ["push", "mapkit"]))
        #expect(try json(.request(id: 9, request))
            == #"{"id":9,"method":"simulator.services","params":{"requires":["push","mapkit"],"sessionID":"h:s"},"type":"req"}"#)
        #expect(try roundTrip(.request(id: 9, request)) == .request(id: 9, request))
        let state = SimulatorServicesState(
            services: [],
            suggestions: [SimulatorServicesState.Suggestion(id: "connectivity.push", entitlement: "aps-environment", file: "A.entitlements", feature: "push")],
            features: [
                SimulatorServicesState.Feature(id: "push", name: "Push", supported: false, keep: ["connectivity.push"]),
                SimulatorServicesState.Feature(id: "mapkit", name: "MapKit", supported: true),
            ])
        let expected = #"{"changed":[],"devices":[],"features":[{"id":"push","keep":["connectivity.push"],"name":"Push","supported":false},"#
            + #"{"id":"mapkit","keep":[],"name":"MapKit","supported":true}],"services":[],"#
            + #""suggestions":[{"entitlement":"aps-environment","feature":"push","file":"A.entitlements","id":"connectivity.push"}]}"#
        let raw = String(decoding: try PercolatorJSON.encoder().encode(state), as: UTF8.self)
        #expect(raw == expected)
        #expect(try PercolatorJSON.decoder().decode(SimulatorServicesState.self, from: Data(raw.utf8)) == state)
        let older = try PercolatorJSON.decoder().decode(
            SimulatorServicesState.self, from: Data(#"{"changed":[],"devices":[],"services":[],"suggestions":[{"entitlement":"e","file":"f","id":"i"}]}"#.utf8))
        #expect(older.features == nil && older.suggestions.first?.feature == nil)
    }

    /// Lossy: a bad feature entry is dropped, a non-list `features` reads nil, bad `keep` entries are dropped; the answer
    /// always decodes.
    @Test func featuresDecodeLossily() throws {
        let base = #""changed":[],"devices":[],"services":[],"suggestions":[{"entitlement":"e","feature":7,"file":"f","id":"i"}]"#
        let raw = #"{"# + base + #","features":[{"id":"a","name":"A","supported":false,"keep":["x",1,"y"]},{"id":"b"},5]}"#
        let state = try PercolatorJSON.decoder().decode(SimulatorServicesState.self, from: Data(raw.utf8))
        #expect(state.features == [SimulatorServicesState.Feature(id: "a", name: "A", supported: false, keep: ["x", "y"])])
        #expect(state.suggestions.first?.feature == nil)
        let notList = try PercolatorJSON.decoder().decode(SimulatorServicesState.self, from: Data((#"{"# + base + #","features":"x"}"#).utf8))
        #expect(notList.features == nil)
    }

    /// Lossy: a non-list reads nil, bad entries are dropped; the device always decodes.
    @Test func deviceLiveStartDecodesLossily() throws {
        let raw = #"{"booted":true,"name":"n","rebootPending":false,"udid":"U","started":["a",5,null,"b"],"startsAtNextBoot":"x"}"#
        let device = try PercolatorJSON.decoder().decode(SimulatorServicesState.Device.self, from: Data(raw.utf8))
        #expect(device.started == ["a", "b"] && device.startsAtNextBoot == nil)
    }

    @Test func unknownSourceReadsAsBuiltIn() throws {
        let raw = #"{"effect":"e","id":"x","name":"X","running":true,"source":"cloud"}"#
        let service = try PercolatorJSON.decoder().decode(SimulatorServicesState.Service.self, from: Data(raw.utf8))
        #expect(service.source == .builtIn)
        #expect(service.memoryMB == nil && service.notInRuntime == nil)
    }

    @Test func deviceServicesOffRoundTripsAndNilIsOmitted() throws {
        let device = SimulatorDevice(udid: "U", name: "n", runtime: "iOS 27.0", state: .booted, isAvailable: true, servicesOff: ["push"])
        let data = try PercolatorJSON.encoder().encode(device)
        #expect(String(decoding: data, as: UTF8.self).contains(#""servicesOff":["push"]"#))
        #expect(try PercolatorJSON.decoder().decode(SimulatorDevice.self, from: data) == device)
        let plain = SimulatorDevice(udid: "U", name: "n", runtime: "iOS 27.0", state: .booted, isAvailable: true)
        let plainText = String(decoding: try PercolatorJSON.encoder().encode(plain), as: UTF8.self)
        #expect(!plainText.contains("servicesOff"))
        #expect(try PercolatorJSON.decoder().decode(SimulatorDevice.self, from: Data(plainText.utf8)).servicesOff == nil)
    }
}

/// Pins (#1323): `project.simulatorServices`, `Service.global|shared`, `HostSettings.simulatorServices`, the
/// `simulators.services.<id>` host setting key. Added in 186.
@Suite(.timeLimit(.minutes(1))) struct ProjectSimulatorServicesWireTests {
    private let project = ProjectID(host: HostID(rawValue: "h"), local: "p")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    @Test func projectRequestGolden() throws {
        let request = Request.projectSimulatorServices(ProjectSimulatorServicesParams(projectID: project, set: ["siri": true], unset: ["maps"]))
        #expect(request.method == "project.simulatorServices")
        let envelope = Envelope.request(id: 3, request)
        #expect(try json(envelope)
            == #"{"id":3,"method":"project.simulatorServices","params":{"projectID":"h:p","set":{"siri":true},"unset":["maps"]},"type":"req"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(envelope)) == envelope)
        let bare = Envelope.request(id: 4, .projectSimulatorServices(ProjectSimulatorServicesParams(projectID: project)))
        #expect(try json(bare) == #"{"id":4,"method":"project.simulatorServices","params":{"projectID":"h:p"},"type":"req"}"#)
        #expect(!ProtocolFeature.isSupported(method: "project.simulatorServices", byPeer: 185))
        #expect(ProtocolFeature.isSupported(method: "project.simulatorServices", byPeer: 186))
    }

    @Test func serviceLayerValuesGoldenAndTolerant() throws {
        let service = SimulatorServicesState.Service(
            id: "siri", name: "Siri", effect: "e", running: true, source: .shared, global: false, shared: true)
        #expect(try json(service) == #"{"effect":"e","global":false,"id":"siri","name":"Siri","running":true,"shared":true,"source":"shared"}"#)
        let plain = SimulatorServicesState.Service(id: "siri", name: "Siri", effect: "e", running: true, source: .builtIn)
        #expect(try json(plain) == #"{"effect":"e","id":"siri","name":"Siri","running":true,"source":"builtIn"}"#)
        // A malformed layer value reads nil, the rest of the row stays.
        let raw = #"{"effect":"e","global":"yes","id":"siri","name":"Siri","running":true,"shared":1,"source":"global"}"#
        let decoded = try PercolatorJSON.decoder().decode(SimulatorServicesState.Service.self, from: Data(raw.utf8))
        #expect(decoded.global == nil && decoded.shared == nil && decoded.source == .global)
    }

    /// 230 (#1517): the entitlement that turned a service on, golden; malformed or absent reads nil and keeps the row.
    @Test func serviceEntitlementGoldenAndTolerant() throws {
        let service = SimulatorServicesState.Service(
            id: "icloud.cloudkit", name: "CloudKit", effect: "e", running: true, source: .entitlement,
            entitlement: .init(key: "com.apple.developer.icloud-services", file: "App/App.entitlements"))
        let raw = #"{"effect":"e","entitlement":{"file":"App/App.entitlements","key":"com.apple.developer.icloud-services"},"#
            + #""id":"icloud.cloudkit","name":"CloudKit","running":true,"source":"entitlement"}"#
        #expect(try json(service) == raw)
        #expect(try PercolatorJSON.decoder().decode(SimulatorServicesState.Service.self, from: Data(raw.utf8)) == service)
        for bad in ["7", #"{"key":"k"}"#, "null"] {
            let text = #"{"effect":"e","entitlement":"# + bad + #","id":"x","name":"X","running":true,"source":"entitlement"}"#
            let decoded = try PercolatorJSON.decoder().decode(SimulatorServicesState.Service.self, from: Data(text.utf8))
            #expect(decoded.entitlement == nil && decoded.source == .entitlement && decoded.running)
        }
    }

    @Test func hostSettingsCarryTheTableTolerantly() throws {
        let service = SimulatorServicesState.Service(id: "siri", name: "Siri", effect: "e", memoryMB: 40, running: false, source: .global, global: false)
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, simulatorServices: [service])
        let data = try PercolatorJSON.encoder().encode(settings)
        #expect(try PercolatorJSON.decoder().decode(HostSettings.self, from: data).simulatorServices == [service])
        #expect(!(try json(HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true))).contains("simulatorServices"))
        let malformed = #"{"autoName":{"enabled":true,"model":[]},"xcslotShims":true,"simulatorServices":{"siri":true}}"#
        #expect(try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(malformed.utf8)).simulatorServices == nil)
    }

    @Test func hostSettingKeyNamesAServiceID() {
        #expect(HostSettingKey.simulatorService("health.home") == "simulators.services.health.home")
        #expect(HostSettingKey.simulatorService(fromKey: "simulators.services.health.home") == "health.home")
        #expect(HostSettingKey.simulatorService(fromKey: "simulators.services.") == nil)
        #expect(HostSettingKey.simulatorService(fromKey: "simulators.service.siri") == nil)
    }
}

/// Pins (#1319): `SimulatorDevice.checkout|project`. Added in 188.
@Suite(.timeLimit(.minutes(1))) struct SimulatorDeviceOwnerWireTests {
    @Test func ownerFieldsRoundTripAndStayOutOfAPlainDevice() throws {
        let device = SimulatorDevice(
            udid: "U", name: "ptr-p-ptr-01-iPhone", runtime: "iOS 27.0", state: .booted, isAvailable: true, checkout: "ptr-01", project: "p")
        let text = String(decoding: try PercolatorJSON.encoder().encode(device), as: UTF8.self)
        #expect(text.contains(#""checkout":"ptr-01""#) && text.contains(#""project":"p""#))
        #expect(try PercolatorJSON.decoder().decode(SimulatorDevice.self, from: Data(text.utf8)) == device)
        let plain = String(decoding: try PercolatorJSON.encoder().encode(
            SimulatorDevice(udid: "U", name: "n", runtime: "r", state: .shutdown, isAvailable: true)), as: UTF8.self)
        #expect(!plain.contains("checkout") && !plain.contains("project"))
    }

    @Test func malformedOwnerFieldsReadNilAndKeepTheDevice() throws {
        let raw = #"{"checkout":1,"isAvailable":true,"name":"n","project":["x"],"runtime":"r","state":"booted","udid":"U"}"#
        let device = try PercolatorJSON.decoder().decode(SimulatorDevice.self, from: Data(raw.utf8))
        #expect(device.checkout == nil && device.project == nil && device.name == "n")
    }
}
