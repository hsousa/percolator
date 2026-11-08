import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct RemoteWireTests {
    static let device = Device(id: "d-0a1b2c3d", name: "iPhone", publicKey: "AAAA", addedAt: Date(timeIntervalSince1970: 100), lastSeen: Date(timeIntervalSince1970: 200))
    static let info = PairingInfo(id: "p1", code: "042517", deviceName: "iPhone", expiresAt: Date(timeIntervalSince1970: 300))

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    @Test func modelsRoundTrip() throws {
        #expect(try roundTrip(Self.device) == Self.device)
        #expect(try roundTrip(Self.info) == Self.info)
        #expect(try roundTrip(PairingResult(id: "p1", outcome: .expired)) == PairingResult(id: "p1", outcome: .expired))
        let status = RemoteStatus(enabled: true, listening: ["127.0.0.1:7777"], failure: "in use", connections: 2)
        #expect(try roundTrip(status) == status)
    }

    @Test func statusWithConfigurationRoundTrips() throws {
        let status = RemoteStatus(enabled: true, listening: ["127.0.0.1:7788"], connections: 0, bind: ["127.0.0.1", "10.0.0.2"], port: 7788, bindFailures: ["10.0.0.2": "address not available"])
        #expect(try roundTrip(status) == status)
    }

    @Test func statusFromVersion17DecodesWithoutTheNewFields() throws {
        let json = #"{"connections":1,"enabled":true,"listening":["127.0.0.1:7777"]}"#
        let status = try PercolatorJSON.decoder().decode(RemoteStatus.self, from: Data(json.utf8))
        #expect(status.bind == nil && status.port == nil && status.bindFailures == nil)
    }

    @Test func requestsRoundTripThroughTheEnvelope() throws {
        let requests: [Request] = [.pairingApprove(id: "p1"), .pairingDeny(id: "p1"), .deviceList, .deviceRevoke(id: "d-1"), .remoteStatus,
            .remoteConfigure(RemoteConfigureParams(enabled: true, bind: ["127.0.0.1"], port: 7788, invitationOnly: false, allInterfaces: nil)),
            .remoteConfigure(RemoteConfigureParams()), .remoteInterfaces]
        for request in requests {
            let envelope = Envelope.request(id: 7, request)
            #expect(try roundTrip(envelope) == envelope)
        }
    }

    @Test func responsesAndEventsRoundTripThroughTheEnvelope() throws {
        let responses: [Response] = [.pairing(Self.info), .devices([Self.device]), .remoteStatus(RemoteStatus(enabled: false, listening: [], failure: nil, connections: 0)),
            .remoteInterfaces([RemoteInterface(name: "en0", address: "192.168.1.5", label: "Wi-Fi", kind: .wifi)]), .remoteInterfaces([])]
        for response in responses {
            let envelope = Envelope.response(id: 7, response)
            #expect(try roundTrip(envelope) == envelope)
        }
        let events: [Event] = [.pairingRequested(Self.info), .pairingResult(PairingResult(id: "p1", outcome: .denied)), .devicesUpdated([Self.device]),
            .remoteStatusUpdated(RemoteStatus(enabled: true, listening: ["127.0.0.1:7777"], connections: 1, hostKey: "AB:CD"))]
        for event in events {
            let envelope = Envelope.event(SequencedEvent(seq: 3, event: event))
            #expect(try roundTrip(envelope) == envelope)
        }
    }

    @Test func remoteStatusWithAPendingPairingRoundTrips() throws {
        let status = RemoteStatus(enabled: true, listening: [], connections: 0, pendingPairing: Self.info)
        let decoded = try roundTrip(status)
        #expect(decoded == status)
        #expect(decoded.pendingPairing == Self.info)
    }

    @Test func deviceAndStatusRoundTripWithTheNewFields() throws {
        var device = Self.device
        device.connected = true
        #expect(try roundTrip(device) == device)
        #expect(try roundTrip(device).connected == true)
        device.isCurrent = true
        #expect(try roundTrip(device) == device)
        #expect(try roundTrip(device).isCurrent == true)
        let status = RemoteStatus(enabled: true, listening: [], connections: 0, hostKey: "AB:CD")
        #expect(try roundTrip(status) == status)
        #expect(try roundTrip(status).hostKey == "AB:CD")
    }

    @Test func deviceAndStatusWithoutTheNewFieldsDecode() throws {
        let deviceJSON = #"{"id":"d-1","name":"n","publicKey":"k","addedAt":"1970-01-01T00:00:00Z"}"#
        let device = try PercolatorJSON.decoder().decode(Device.self, from: Data(deviceJSON.utf8))
        #expect(device.connected == nil)
        #expect(device.isCurrent == nil)
        let statusJSON = #"{"enabled":true,"listening":[],"connections":1}"#
        let status = try PercolatorJSON.decoder().decode(RemoteStatus.self, from: Data(statusJSON.utf8))
        #expect(status.hostKey == nil)
    }

    @Test func remoteStatusWithoutPendingPairingDecodes() throws {
        let json = #"{"enabled":true,"listening":["127.0.0.1:7777"],"connections":1}"#
        let status = try PercolatorJSON.decoder().decode(RemoteStatus.self, from: Data(json.utf8))
        #expect(status.pendingPairing == nil)
        #expect(status.connections == 1)
    }

    @Test func helloWithoutTheNewFieldsDecodes() throws {
        let hello = try PercolatorJSON.decoder().decode(Hello.self, from: Data(#"{"protocolVersion":12,"clientKind":"test"}"#.utf8))
        #expect(hello.transport == nil)
        #expect(hello.deviceName == nil)
    }

    @Test func helloWithTheNewFieldsRoundTrips() throws {
        let hello = Hello(protocolVersion: 13, clientKind: .test, transport: "remote", deviceName: "iPhone")
        #expect(try roundTrip(hello) == hello)
    }

    @Test func deviceWithoutLastSeenDecodes() throws {
        let json = #"{"id":"d-1","name":"n","publicKey":"AAAA","addedAt":"1970-01-01T00:00:00Z"}"#
        let decoder = PercolatorJSON.decoder()
        let device = try decoder.decode(Device.self, from: Data(json.utf8))
        #expect(device.lastSeen == nil)
    }

    @Test func pairingInfoWithoutDeviceNameDecodes() throws {
        let json = #"{"id":"p","code":"000000","expiresAt":"1970-01-01T00:00:00Z"}"#
        let info = try PercolatorJSON.decoder().decode(PairingInfo.self, from: Data(json.utf8))
        #expect(info.deviceName == nil)
        #expect(info.code == "000000")
    }

    @Test func newErrorCodesRoundTripAndUnknownMapsToInternalError() throws {
        for code in [ProtocolError.Code.pairingBusy, .notPaired] {
            let error = ProtocolError(code: code, message: "m")
            #expect(try roundTrip(error) == error)
        }
        let unknown = try PercolatorJSON.decoder().decode(ProtocolError.self, from: Data(#"{"code":"fromTheFuture","message":"m"}"#.utf8))
        #expect(unknown.code == .internalError)
    }

    @Test func unknownRemoteMethodFailsToDecode() {
        let json = #"{"type":"req","id":1,"method":"pairing.bogus","params":"x"}"#
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) }
    }
}
