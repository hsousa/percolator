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
