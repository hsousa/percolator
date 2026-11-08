import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SimulatorWireTests {
    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    }

    @Test func deviceRoundTripsAndUnknownStateIsTolerated() throws {
        let device = SimulatorDevice(udid: "A1", name: "iPhone 18 Pro", runtime: "iOS 27.0", state: .booted, isAvailable: true)
        #expect(try roundTrip(device) == device)
        let json = #"{"udid":"A1","name":"x","runtime":"r","state":"Hibernating","isAvailable":true}"#
        let decoded = try JSONDecoder().decode(SimulatorDevice.self, from: Data(json.utf8))
        #expect(decoded.state == .unknown)
    }

    @Test func controlParamsRoundTrip() throws {
        let params = SimulatorControlParams(
            sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), udid: "A1", setting: .reduceMotion, value: "on")
        #expect(try roundTrip(params) == params)
    }

    @Test func requestsAndResponsesRoundTrip() throws {
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let device = SimulatorDeviceParams(sessionID: session, udid: "A1")
        let requests: [Request] = [
            .simulatorList(SessionTarget(sessionID: session)), .simulatorBoot(device), .simulatorShutdown(device),
            .simulatorAttach(device), .simulatorDetach(device),
            .simulatorControl(SimulatorControlParams(sessionID: session, udid: "A1", setting: .appearance, value: "dark")),
            .simulatorInput(SimulatorInputParams(sessionID: session, udid: "A1", seq: 1, events: [
                SimulatorTouch(phase: .down, x: 0.5, y: 0.5, pointer: 0)])),
            .simulatorScreenshot(SimulatorScreenshotParams(sessionID: session, udid: "A1", attachTo: nil)),
        ]
        for request in requests {
            let envelope = Envelope.request(id: 1, request)
            #expect(try roundTrip(envelope) == envelope)
        }
        let responses: [Response] = [
            .simulators([SimulatorDevice(udid: "A1", name: "n", runtime: "r", state: .shutdown, isAvailable: true)]),
            .simulatorScreenshot(SimulatorScreenshot(png: Data([1, 2, 3]), attachmentID: nil)),
        ]
        for response in responses {
            let envelope = Envelope.response(id: 1, response)
            #expect(try roundTrip(envelope) == envelope)
        }
    }

    private func json(_ envelope: Envelope) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(envelope), as: UTF8.self)
    }

    @Test func inputBatchGolden() throws {
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let request = Request.simulatorInput(SimulatorInputParams(sessionID: session, udid: "A1", seq: 7, events: [
            SimulatorTouch(phase: .down, x: 0.25, y: 0.5, pointer: 0), SimulatorTouch(phase: .up, x: 0.25, y: 0.5, pointer: 0)]))
        let envelope = Envelope.request(id: 3, request)
        let text = try json(envelope)
        #expect(text == #"{"id":3,"method":"simulator.input","params":{"events":[{"phase":"down","pointer":0,"x":0.25,"y":0.5},{"phase":"up","pointer":0,"x":0.25,"y":0.5}],"seq":7,"sessionID":"h:s","udid":"A1"},"type":"req"}"#)
        #expect(try JSONDecoder().decode(Envelope.self, from: Data(text.utf8)) == envelope)
    }

    @Test func controlRequestGolden() throws {
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        let envelope = Envelope.request(id: 4, .simulatorControl(
            SimulatorControlParams(sessionID: session, udid: "A1", setting: .locationSet, value: "37.33,-122.03")))
        let text = try json(envelope)
        #expect(text == #"{"id":4,"method":"simulator.control","params":{"sessionID":"h:s","setting":"locationSet","udid":"A1","value":"37.33,-122.03"},"type":"req"}"#)
        #expect(try JSONDecoder().decode(Envelope.self, from: Data(text.utf8)) == envelope)
    }

    @Test func unknownSettingFailsToDecode() {
        let text = #"{"sessionID":"h:s","udid":"A1","setting":"teleport","value":"x"}"#
        #expect(throws: DecodingError.self) { _ = try JSONDecoder().decode(SimulatorControlParams.self, from: Data(text.utf8)) }
    }
}
