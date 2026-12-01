import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The person is at a Mac: the away rule holds every ordinary push back.
struct NeverAwayGate: PushRoutingGate {
    func isAway(device: String, kind: NotificationKind) async -> Bool { false }
}

/// What each `/send` came to per device, and `push.test` (#1131).
@Suite(.timeLimit(.minutes(1))) struct PushSenderDeliveryTests {
    typealias Rig = PushSenderTests.Rig
    static let sentAt = Date(timeIntervalSince1970: 1_000)

    static func session(_ local: String, unread: Bool = false) -> Session { PushSenderTests.session(local, unread: unread) }
    static func registration(_ id: String, kinds: [NotificationKind] = NotificationKind.allCases, muted: Bool = false, relay: String = PushSenderTests.relay)
        -> PushRegistration {
        PushSenderTests.registration(id, kinds: kinds, muted: muted, relay: relay)
    }

    private func recorded(_ rig: Rig, count: Int) async -> [(device: String, delivery: PushDelivery)] {
        _ = await pollUntil { rig.recorded.withLock { $0.count } >= count }
        return rig.recorded.withLock { $0 }
    }

    @Test(arguments: [
        (204, PushDeliveryResult.ok, String?.none),
        (200, .ok, nil),
        (404, .gone, nil),
        (410, .gone, nil),
        (500, .relayError, "HTTP 500"),
        (429, .relayError, "HTTP 429"),
    ])
    func eachSendRecordsWhatTheRelayAnswered(status: Int, result: PushDeliveryResult, error: String?) async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")])
        rig.relay.statuses.withLock { $0["/send"] = status }
        await rig.upsert(Self.session("s", unread: true))
        let records = await recorded(rig, count: 1)
        #expect(records.map(\.device) == ["d"])
        #expect(records.first?.delivery == PushDelivery(sentAt: Self.sentAt, result: result, error: error))
        await rig.stop()
    }

    @Test func aTransportFailureIsARelayErrorWithItsWords() async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")])
        rig.relay.failure.withLock { $0 = "offline" }
        await rig.upsert(Self.session("s", unread: true))
        let records = await recorded(rig, count: 1)
        let delivery = try #require(records.first?.delivery)
        #expect(delivery.result == .relayError)
        #expect(delivery.error == "offline")
        await rig.stop()
    }

    @Test func aStuckRelayIsRecordedAsATimeout() async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")])
        rig.relay.stuck.withLock { $0 = true }
        await rig.upsert(Self.session("s", unread: true))
        _ = await rig.sent("/send", count: 1)
        await rig.timeoutClock.waitForSleepers(1)
        rig.timeoutClock.advance(by: .seconds(5))
        let records = await recorded(rig, count: 1)
        #expect(records.first?.delivery == PushDelivery(sentAt: Self.sentAt, result: .timeout, error: nil))
        await rig.stop()
    }

    /// The record carries the relay id the push went to, so a registration replaced meanwhile isn't marked.
    @Test func theRecordNamesTheRelayIDItWentTo() async throws {
        let relayIDs = Locked<[String]>([])
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r-1")], recordedRelayIDs: relayIDs)
        await rig.upsert(Self.session("s", unread: true))
        _ = await recorded(rig, count: 1)
        #expect(relayIDs.withLock { $0 } == ["r-1"])
        await rig.stop()
    }

    @Test func clearsRecordNothing() async throws {
        let rig = await Rig([Self.session("s")], registrations: ["d": Self.registration("r")])
        await rig.upsert(Self.session("s", unread: true))
        _ = await recorded(rig, count: 1)
        await rig.upsert(Self.session("s"))
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(2))
        _ = await rig.sent("/clear", count: 1)
        _ = await pollUntil { await rig.sender.inFlight == 0 }
        #expect(rig.recorded.withLock { $0.count } == 1)
        await rig.stop()
    }

    @Test func aTestGoesPastAwayKindsAndAForegroundLinkButNotMute() async throws {
        let rig = await Rig([], registrations: [
            "fg": Self.registration("r-fg", kinds: []),
            "muted": Self.registration("r-muted", muted: true),
            "relay": Self.registration("r-relay", relay: "https://other.example.com"),
        ], gate: NeverAwayGate())
        rig.connected.withLock { $0 = ["fg"] }
        let results = try await rig.sender.test(deviceID: nil, paired: ["fg", "muted", "relay", "bare"])
        #expect(results == [
            PushTestResult(deviceID: "fg", outcome: .ok),
            PushTestResult(deviceID: "muted", outcome: .muted),
            PushTestResult(deviceID: "relay", outcome: .relayNotAllowed),
        ])
        let sent = rig.relay.sent("/send")
        #expect(sent.map { $0.json["id"] } == ["r-fg"])
        let request = try #require(sent.first)
        let alert = try PushSenderTests.open(request, as: PushAlert.self)
        #expect(alert.kind == .test)
        #expect(alert.sessionID == nil)
        #expect(alert.title == "Test notification from Mac")
        #expect(request.json["category"] == "info")
        #expect(request.json["level"] == "active")
        // Recorded like any send; never tracked for a clear.
        #expect(rig.recorded.withLock { $0.map(\.device) } == ["fg"])
        #expect(await rig.sender.trackedIDs.isEmpty)
        await rig.stop()
    }

    @Test func aTestForOneDeviceAnswersWhatTheRelaySaid() async throws {
        let rig = await Rig([], registrations: ["a": Self.registration("r-a"), "b": Self.registration("r-b")])
        rig.relay.statuses.withLock { $0["/send"] = 503 }
        let results = try await rig.sender.test(deviceID: "b", paired: ["a", "b"])
        #expect(results == [PushTestResult(deviceID: "b", outcome: .relayError, error: "HTTP 503")])
        #expect(rig.relay.sent("/send").map { $0.json["id"] } == ["r-b"])
        await rig.stop()
    }

    @Test func aTestToAGoneDeviceForgetsIt() async throws {
        let rig = await Rig([], registrations: ["d": Self.registration("r")])
        rig.relay.statuses.withLock { $0["/send"] = 410 }
        #expect(try await rig.sender.test(deviceID: "d", paired: ["d"]) == [PushTestResult(deviceID: "d", outcome: .gone)])
        #expect(rig.forgotten.withLock { $0 } == ["d/r"])
        await rig.stop()
    }

    @Test func aTestTimesOut() async throws {
        let rig = await Rig([], registrations: ["d": Self.registration("r")])
        rig.relay.stuck.withLock { $0 = true }
        let task = Task { try await rig.sender.test(deviceID: "d", paired: ["d"]) }
        await rig.timeoutClock.waitForSleepers(1)
        rig.timeoutClock.advance(by: .seconds(5))
        #expect(try await task.value == [PushTestResult(deviceID: "d", outcome: .timeout)])
        await rig.stop()
    }

    @Test func aTestForAPairedDeviceWithoutARegistrationSaysSo() async throws {
        let rig = await Rig([], registrations: [:])
        #expect(try await rig.sender.test(deviceID: "d", paired: ["d"]) == [PushTestResult(deviceID: "d", outcome: .notRegistered)])
        #expect(try await rig.sender.test(deviceID: nil, paired: ["d"]).isEmpty, "every registered device: none")
        #expect(rig.relay.sent("/send").isEmpty)
        await rig.stop()
    }

    @Test func aTestForAnUnknownDeviceIsNotFound() async throws {
        let rig = await Rig([], registrations: ["d": Self.registration("r")])
        await #expect(throws: ProtocolError.self) { try await rig.sender.test(deviceID: "x", paired: ["d"]) }
        do {
            _ = try await rig.sender.test(deviceID: "x", paired: ["d"])
        } catch let error as ProtocolError {
            #expect(error.code == .notFound)
        }
        #expect(rig.relay.sent("/send").isEmpty)
        await rig.stop()
    }
}

/// `push.test` as the daemon answers it (`PushSender.answer`): paired devices from the device store.
@Suite(.timeLimit(.minutes(1))) struct PushTestRequestTests {
    @Test func theAnswerCoversThePairedDevicesAndRefusesAnUnknownOne() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let devices = DeviceStore(database: try testDatabase(in: temp.url))
        await devices.load()
        let phone = try await devices.add(name: "Phone", key: Data(repeating: 1, count: 32))
        let pad = try await devices.add(name: "Pad", key: Data(repeating: 2, count: 32))
        let rig = await PushSenderTests.Rig([], registrations: [phone.id: PushSenderTests.registration("r-phone")])
        #expect(await rig.sender.answer(PushTestParams(), devices: devices) == .pushTest([PushTestResult(deviceID: phone.id, outcome: .ok)]))
        #expect(await rig.sender.answer(PushTestParams(deviceID: pad.id), devices: devices)
            == .pushTest([PushTestResult(deviceID: pad.id, outcome: .notRegistered)]))
        guard case .failure(let error) = await rig.sender.answer(PushTestParams(deviceID: "d-00000000"), devices: devices) else {
            Issue.record("expected notFound")
            await rig.stop()
            return
        }
        #expect(error.code == .notFound)
        await rig.stop()
    }
}
