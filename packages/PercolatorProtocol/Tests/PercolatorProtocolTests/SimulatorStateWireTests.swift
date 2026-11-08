import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SimulatorStateWireTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let tab = SimulatorTabID(host: host, local: "t1")
    static let udid = "6F1D2B3A-0000-4000-8000-000000000001"

    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    private func json(_ envelope: Envelope) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self)
    }

    @Test func theSimulatorSurfaceRoundTripsAndABadIDStaysUnknown() throws {
        #expect(try roundTrip(Surface.simulator(Self.tab)) == .simulator(Self.tab))
        #expect(Surface.simulator(Self.tab).id == "simulator:h:t1")
        let bad = try PercolatorJSON.decoder().decode(Surface.self, from: Data(#"{"kind":"simulator","id":"nohost"}"#.utf8))
        #expect(bad == .unknown(kind: "simulator", id: "nohost"))
    }

    @Test func hostileSurfaceKindsDecodeAsUnknownAndKeepTheirFields() throws {
        let raw = #"{"kind":"simulator2","id":"h:x","udid":"../../etc","extra":{"a":1}}"#
        let surface = try PercolatorJSON.decoder().decode(Surface.self, from: Data(raw.utf8))
        guard case .unknown(let kind, let id, let extra) = surface else { Issue.record("\(surface)"); return }
        #expect(kind == "simulator2")
        #expect(id == "h:x")
        #expect(extra.keys.sorted() == ["extra", "udid"])
        let kindless = try PercolatorJSON.decoder().decode(Surface.self, from: Data(#"{"id":"h:x"}"#.utf8))
        #expect(kindless == .unknown(kind: "", id: "h:x"))
    }

    @Test func aSessionWithoutSimulatorTabsDecodesNilAndAGarbledListToo() throws {
        let base = #"{"id":"h:s","projectID":"h:p","name":"n","workspace":{"root":{}},"status":"idle","agents":[],"createdAt":"1970-01-01T00:00:00.000Z","lastActivityAt":"1970-01-01T00:00:00.000Z""#
        let old = try PercolatorJSON.decoder().decode(Session.self, from: Data((base + "}").utf8))
        #expect(old.simulatorTabs == nil)
        let garbled = try PercolatorJSON.decoder().decode(Session.self, from: Data((base + #","simulatorTabs":7}"#).utf8))
        #expect(garbled.simulatorTabs == nil)
        var session = old
        session.simulatorTabs = [SimulatorTab(id: Self.tab, udid: Self.udid), SimulatorTab(id: SimulatorTabID(host: Self.host, local: "t2"))]
        #expect(try roundTrip(session).simulatorTabs == session.simulatorTabs)
    }

    @Test func workerStatusDecodesUnknownAsStopped() throws {
        let decoded = try PercolatorJSON.decoder().decode([SimulatorWorkerStatus].self, from: Data(#"["running","fused","melting"]"#.utf8))
        #expect(decoded == [.running, .fused, .stopped])
    }

    @Test func deviceStateFillsMissingFieldsWithDefaults() throws {
        let state = try PercolatorJSON.decoder().decode(SimulatorDeviceState.self, from: Data(#"{"udid":"U","status":"running"}"#.utf8))
        #expect(state == SimulatorDeviceState(udid: "U", status: .running))
    }

    @Test func settingValuesAnswerBySetting() {
        let values = SimulatorSettingValues(appearance: "dark", reduceMotion: "on", location: "1.000000,2.000000")
        #expect(values[.appearance] == "dark")
        #expect(values[.reduceMotion] == "on")
        #expect(values[.locationSet] == "1.000000,2.000000")
        #expect(values[.locationClear] == nil)
        #expect(values[.liquidGlass] == nil)
    }

    @Test func theSimulatorEnvelopeRoundTrips() throws {
        let state = SimulatorState(
            sessionID: Self.session,
            devices: [SimulatorDevice(udid: Self.udid, name: "iPhone 17 Pro", runtime: "iOS 27.0", state: .booted, isAvailable: true)],
            attached: [SimulatorDeviceState(udid: Self.udid, status: .fused, capabilities: ["hid"], orientationDegrees: 90,
                                            settings: SimulatorSettingValues(appearance: "light"), axReason: "no SDK")])
        let decoded = try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(Envelope.simulator(state)))
        #expect(decoded == .simulator(state))
        #expect(try json(.simulator(state)).contains(#""type":"simulator""#))
    }

    @Test(arguments: [
        Request.simulatorSubscribe(SessionTarget(sessionID: session)),
        .simulatorUnsubscribe(SessionTarget(sessionID: session)),
        .simulatorRecover(SimulatorDeviceParams(sessionID: session, udid: udid)),
        .simulatorButton(SimulatorButtonParams(sessionID: session, udid: udid, button: .lock)),
        .simulatorRotate(SimulatorDeviceParams(sessionID: session, udid: udid)),
        .simulatorErase(SimulatorDeviceParams(sessionID: session, udid: udid)),
        .simulatorOpenTab(SimulatorOpenTabParams(sessionID: session, udid: nil, region: .main)),
        .simulatorSetTabDevice(SimulatorTabDeviceParams(sessionID: session, tabID: tab, udid: udid)),
    ])
    func newRequestsRoundTrip(_ request: Request) throws {
        let decoded = try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(Envelope.request(id: 3, request)))
        #expect(decoded == .request(id: 3, request))
    }

    @Test func anUnknownButtonFailsTheRequestDecode() {
        let raw = #"{"type":"req","id":1,"method":"simulator.button","params":{"sessionID":"h:s","udid":"U","button":"siri"}}"#
        #expect(throws: (any Error).self) { try PercolatorJSON.decoder().decode(Envelope.self, from: Data(raw.utf8)) }
    }

    @Test func theTabAnswerAndTheScreenshotAttachmentRoundTrip() throws {
        let tab = Envelope.response(id: 2, .simulatorTab(Self.tab))
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(tab)) == tab)
        let id = AttachmentID(rawValue: String(repeating: "a", count: 64))!
        let info = AttachmentInfo(id: id, name: "Simulator.png", kind: .image, mimeType: "image/png", size: 3)
        let shot = SimulatorScreenshot(png: Data([1, 2, 3]), attachmentID: id, attachment: info)
        #expect(try roundTrip(shot) == shot)
        let older = try PercolatorJSON.decoder().decode(SimulatorScreenshot.self, from: Data(#"{"png":"AQID"}"#.utf8))
        #expect(older.attachment == nil)
    }
}
