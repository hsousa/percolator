import Foundation
import Testing
@testable import PercolatorProtocol

/// The protocol window (163, #1142, ADR 0036): the accept rule, `minimumPeer` on the handshake messages, `unsupported`.
@Suite(.timeLimit(.minutes(1))) struct ProtocolWindowWireTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(json.utf8))
    }

    private func json(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    // MARK: rule

    @Test func overlappingWindowsAcceptEachOther() {
        let newer = ProtocolWindow(current: 170, minimumPeer: 165)
        let older = ProtocolWindow(current: 166, minimumPeer: 160)
        #expect(newer.outdated(against: older) == nil)
        #expect(older.outdated(against: newer) == nil)
        #expect(newer.accepts(older) && older.accepts(newer))
    }

    @Test func aPeerBelowTheFloorIsTheOutdatedSide() {
        let this = ProtocolWindow(current: 170, minimumPeer: 165)
        let peer = ProtocolWindow(current: 164, minimumPeer: 160)
        #expect(this.outdated(against: peer) == .peer)
        #expect(peer.outdated(against: this) == .this)
        #expect(!this.accepts(peer))
    }

    @Test func thisBelowThePeersFloorIsTheOutdatedSide() {
        let this = ProtocolWindow(current: 164, minimumPeer: 164)
        let peer = ProtocolWindow(current: 170, minimumPeer: 166)
        #expect(this.outdated(against: peer) == .this)
    }

    @Test func aPeerWithNoFloorIsExactMatch() {
        let legacy = ProtocolWindow(current: 162, minimumPeer: nil)
        #expect(legacy.minimumPeer == 162 && legacy.isExact)
        // A newer build whose floor admits 162 still can't talk to it: the legacy peer only speaks its own version.
        #expect(ProtocolWindow(current: 163, minimumPeer: 160).outdated(against: legacy) == .peer)
        #expect(legacy.outdated(against: ProtocolWindow(current: 163, minimumPeer: 160)) == .this)
        #expect(ProtocolWindow(current: 161, minimumPeer: 150).outdated(against: legacy) == .this)
        #expect(legacy.accepts(ProtocolWindow(current: 162, minimumPeer: nil)))
        #expect(legacy.accepts(ProtocolWindow(current: 162, minimumPeer: 150)))
    }

    @Test func equalVersionsAlwaysAccept() {
        #expect(ProtocolVersion.window.accepts(ProtocolVersion.window))
    }

    @Test func aBuildAtCurrentHasItsFloorAndAnyOtherVersionOnlyItself() {
        #expect(ProtocolVersion.window(speaking: ProtocolVersion.current) == ProtocolVersion.window)
        let other = ProtocolVersion.window(speaking: ProtocolVersion.current + 4)
        #expect(other == ProtocolWindow(current: ProtocolVersion.current + 4, minimumPeer: ProtocolVersion.current + 4))
        #expect(!other.isExact)
    }

    @Test func aFloorAboveCurrentIsCut() {
        #expect(ProtocolWindow(current: 163, minimumPeer: 900).minimumPeer == 163)
    }

    // MARK: wire

    @Test func helloCarriesItsFloor() throws {
        let hello = Hello(protocolVersion: 163, clientKind: .ios, minimumPeer: 160)
        #expect(try json(hello) == #"{"clientKind":"ios","minimumPeer":160,"protocolVersion":163}"#)
        #expect(try decode(Hello.self, #"{"clientKind":"ios","minimumPeer":160,"protocolVersion":163}"#).window
            == ProtocolWindow(current: 163, minimumPeer: 160))
    }

    @Test func helloWithoutOrWithAMalformedFloorReadsExactMatch() throws {
        for raw in [#""#, #","minimumPeer":"160""#, #","minimumPeer":0"#, #","minimumPeer":-3"#, #","minimumPeer":null"#] {
            let hello = try decode(Hello.self, #"{"clientKind":"mac","protocolVersion":162\#(raw)}"#)
            #expect(hello.minimumPeer == nil, "\(raw)")
            #expect(hello.window == ProtocolWindow(current: 162, minimumPeer: nil), "\(raw)")
        }
        #expect(try json(Hello(protocolVersion: 162, clientKind: .mac)) == #"{"clientKind":"mac","protocolVersion":162}"#)
    }

    @Test func welcomeCarriesItsFloor() throws {
        let welcome = Welcome(
            protocolVersion: 163, daemonVersion: "1", hostID: HostID(rawValue: "h"), snapshot: Snapshot(projects: [], sessions: []), seq: 0,
            minimumPeer: 161)
        let decoded = try decode(Welcome.self, try json(welcome))
        #expect(decoded.minimumPeer == 161)
        #expect(decoded.window == ProtocolWindow(current: 163, minimumPeer: 161))
        let legacy = Welcome(
            protocolVersion: 162, daemonVersion: "1", hostID: HostID(rawValue: "h"), snapshot: Snapshot(projects: [], sessions: []), seq: 0)
        #expect(!(try json(legacy)).contains("minimumPeer"))
        var object = try #require(JSONSerialization.jsonObject(with: Data(try json(legacy).utf8)) as? [String: Any])
        object["minimumPeer"] = "x"
        let malformed = try PercolatorJSON.decoder().decode(Welcome.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(malformed.minimumPeer == nil)
        #expect(malformed.window == ProtocolWindow(current: 162, minimumPeer: nil))
    }

    @Test func versionMismatchCarriesItsFloor() throws {
        let mismatch = VersionMismatch(daemonVersion: "1.2", protocolVersion: 170, minimumPeer: 165)
        #expect(try json(mismatch) == #"{"daemonVersion":"1.2","minimumPeer":165,"protocolVersion":170}"#)
        #expect(try decode(VersionMismatch.self, #"{"daemonVersion":"1.2","minimumPeer":165,"protocolVersion":170}"#) == mismatch)
        let legacy = try decode(VersionMismatch.self, #"{"daemonVersion":"1.2","minimumPeer":true,"protocolVersion":162}"#)
        #expect(legacy.minimumPeer == nil)
        #expect(legacy.window == ProtocolWindow(current: 162, minimumPeer: nil))
    }

    @Test func unsupportedIsAnErrorCode() throws {
        let error = ProtocolError(code: .unsupported, message: "m")
        #expect(try json(error) == #"{"code":"unsupported","message":"m"}"#)
        #expect(try decode(ProtocolError.self, #"{"code":"unsupported","message":"m"}"#).code == .unsupported)
    }

    @Test func anUnknownMethodThrowsUnknownRequestMethod() throws {
        let frame = Frame(kind: .control, payload: Data(#"{"id":4,"method":"future.thing","params":{},"type":"req"}"#.utf8))
        #expect(throws: UnknownRequestMethod(method: "future.thing")) { try Envelope(frame: frame) }
    }

    @Test func aKnownMethodWithBadParamsIsNoUnknownMethod() throws {
        let frame = Frame(kind: .control, payload: Data(#"{"id":4,"method":"project.add","params":{"nope":1},"type":"req"}"#.utf8))
        #expect(throws: DecodingError.self) { try Envelope(frame: frame) }
    }

    // MARK: features

    @Test func aMethodWithoutAnEntryIsAlwaysSupported() {
        #expect(ProtocolFeature.isSupported(method: "hello", byPeer: 1, in: []))
    }

    @Test func aGatedMethodNeedsThePeersVersion() {
        let table = [ProtocolFeature(method: "session.list", since: 170)]
        #expect(!ProtocolFeature.isSupported(method: "session.list", byPeer: 169, in: table))
        #expect(ProtocolFeature.isSupported(method: "session.list", byPeer: 170, in: table))
        let refusal = ProtocolFeature.refusal(for: .slotsTimelines, peerVersion: 169, in: [ProtocolFeature(method: "slots.timelines", since: 170)])
        #expect(refusal?.code == .unsupported)
        #expect(ProtocolFeature.refusal(for: .slotsTimelines, peerVersion: 170, in: [ProtocolFeature(method: "slots.timelines", since: 170)]) == nil)
    }
}
