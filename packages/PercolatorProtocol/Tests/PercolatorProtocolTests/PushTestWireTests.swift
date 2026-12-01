import Foundation
import Testing
@testable import PercolatorProtocol

/// `push.test`, `DevicePush.lastSentAt|lastResult|lastError`, `NotificationKind.test` (162, #1131).
@Suite(.timeLimit(.minutes(1)))
struct PushTestWireTests {
    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(text.utf8))
    }

    @Test func testRequestGolden() throws {
        let one = try json(Envelope.request(id: 5, .pushTest(PushTestParams(deviceID: "d-1"))))
        #expect(one == #"{"id":5,"method":"push.test","params":{"deviceID":"d-1"},"type":"req"}"#)
        guard case .request(_, .pushTest(let decoded)) = try decode(Envelope.self, one) else {
            Issue.record("not a push.test")
            return
        }
        #expect(decoded.deviceID == "d-1")
        let all = try json(Envelope.request(id: 6, .pushTest(PushTestParams())))
        #expect(all == #"{"id":6,"method":"push.test","params":{},"type":"req"}"#)
        guard case .request(_, .pushTest(let every)) = try decode(Envelope.self, all) else {
            Issue.record("not a push.test")
            return
        }
        #expect(every.deviceID == nil)
    }

    @Test func testParamsRefuseAMalformedDeviceID() {
        // Strict: a malformed id must never widen to every device.
        #expect(throws: (any Error).self) { try decode(PushTestParams.self, #"{"deviceID":3}"#) }
    }

    @Test func testResponseGolden() throws {
        let results = [
            PushTestResult(deviceID: "d-1", outcome: .ok),
            PushTestResult(deviceID: "d-2", outcome: .relayError, error: "HTTP 500"),
            PushTestResult(deviceID: "d-3", outcome: .muted),
        ]
        let text = try json(Envelope.response(id: 5, .pushTest(results)))
        #expect(text == #"{"id":5,"ok":true,"result":{"kind":"pushTest","value":[{"deviceID":"d-1","outcome":"ok"},{"deviceID":"d-2","error":"HTTP 500","outcome":"relayError"},{"deviceID":"d-3","outcome":"muted"}]},"type":"res"}"#)
        guard case .response(_, .pushTest(let decoded)) = try decode(Envelope.self, text) else {
            Issue.record("not a pushTest")
            return
        }
        #expect(decoded == results)
    }

    @Test(arguments: ["ok", "gone", "relayError", "timeout", "muted", "relayNotAllowed", "notRegistered"])
    func testOutcomesRoundTrip(_ raw: String) throws {
        let result = try decode(PushTestResult.self, #"{"deviceID":"d","outcome":"\#(raw)"}"#)
        #expect(result.outcome.rawValue == raw)
    }

    @Test func testResultToleratesNewerOutcomesAndBadErrors() throws {
        #expect(try decode(PushTestResult.self, #"{"deviceID":"d","outcome":"later"}"#).outcome == .unknown)
        #expect(try decode(PushTestResult.self, #"{"deviceID":"d","outcome":"ok","error":4}"#).error == nil)
        #expect(throws: (any Error).self) { try decode(PushTestResult.self, #"{"outcome":"ok"}"#) }
    }

    @Test func devicePushDeliveryGolden() throws {
        let push = DevicePush(
            registered: true, kinds: [.waiting], muted: false, lastSentAt: Date(timeIntervalSince1970: 0), lastResult: .gone,
            lastError: "HTTP 410")
        let text = try json(push)
        #expect(text == #"{"kinds":["waiting"],"lastError":"HTTP 410","lastResult":"gone","lastSentAt":"1970-01-01T00:00:00.000Z","muted":false,"registered":true}"#)
        #expect(try decode(DevicePush.self, text) == push)
        // Never sent: the fields are omitted.
        #expect(try json(DevicePush(registered: true, kinds: [], muted: false)) == #"{"kinds":[],"muted":false,"registered":true}"#)
    }

    @Test func devicePushDeliveryToleratesMalformedFields() throws {
        let push = try decode(DevicePush.self, #"{"registered":true,"lastSentAt":"x","lastResult":"later","lastError":3}"#)
        #expect(push.lastSentAt == nil)
        #expect(push.lastResult == nil)
        #expect(push.lastError == nil)
        #expect(push.registered)
    }

    @Test func everyDeliveryResultIsATestOutcomeOfTheSameName() {
        for result in PushDeliveryResult.allCases {
            #expect(PushTestOutcome(result).rawValue == result.rawValue)
        }
    }

    @Test func aTestNotificationsFactsCarryNoDetailAndSayTheTestWords() {
        let host = HostID(rawValue: "h")
        let session = Session(
            id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
            status: .idle, agents: [], createdAt: .distantPast, lastActivityAt: .distantPast)
        let facts = NotificationText.Facts(
            HostNotification(id: "n", sessionID: session.id, kind: .test), session: session, projectName: "p", hostName: "Studio")
        #expect(facts.detail == nil)
        #expect(NotificationText.make(facts) == NotificationText.test(hostName: "Studio"))
    }

    @Test func testKindIsANotificationKind() throws {
        #expect(NotificationKind(rawValue: "test") == .test)
        #expect(try decode(NotificationsSubscribeParams.self, #"{"kinds":["test"]}"#).kinds == [.test])
    }
}
