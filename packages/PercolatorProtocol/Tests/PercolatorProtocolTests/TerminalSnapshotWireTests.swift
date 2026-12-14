import Foundation
import Testing
@testable import PercolatorProtocol

/// `TerminalSubscription.snapshot` (198, #1386).
@Suite(.timeLimit(.minutes(1))) struct TerminalSnapshotWireTests {
    static let terminalID = TerminalID(host: HostID(rawValue: "h"), local: "t")
    static let info = TerminalInfo(id: terminalID, name: "zsh", command: nil, cwd: "/", createdAt: Date(timeIntervalSince1970: 0))

    func subscription(snapshot: Bool?) -> TerminalSubscription {
        TerminalSubscription(terminalID: Self.terminalID, streamID: 3, replayStart: 5, replayEnd: 9, cols: 80, rows: 24, info: Self.info, snapshot: snapshot)
    }

    func json(_ value: some Encodable) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any] ?? [:]
    }

    func decode(_ object: [String: Any]) throws -> TerminalSubscription {
        try PercolatorJSON.decoder().decode(TerminalSubscription.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func snapshotRoundTripsAndIsLeftOutWhenNil() throws {
        let snapshot = subscription(snapshot: true)
        #expect(try PercolatorJSON.decoder().decode(TerminalSubscription.self, from: PercolatorJSON.encoder().encode(snapshot)) == snapshot)
        #expect(try json(snapshot)["snapshot"] as? Bool == true)
        #expect(try json(subscription(snapshot: nil))["snapshot"] == nil)
    }

    @Test func olderDaemonsSubscriptionIsAByteReplay() throws {
        var object = try json(subscription(snapshot: nil))
        object["snapshot"] = nil
        let decoded = try decode(object)
        #expect(decoded.snapshot == nil)
        #expect(!decoded.isSnapshot)
    }

    @Test func malformedSnapshotReadsAsByteReplay() throws {
        var object = try json(subscription(snapshot: true))
        object["snapshot"] = "yes"
        let decoded = try decode(object)
        #expect(decoded.snapshot == nil)
        #expect(!decoded.isSnapshot)
        #expect(decoded.replayEnd == 9)
    }

    @Test func falseIsAByteReplay() {
        #expect(!subscription(snapshot: false).isSnapshot)
        #expect(subscription(snapshot: true).isSnapshot)
    }

    @Test func snapshotVersionIsPinned() {
        #expect(ProtocolVersion.terminalSnapshot == 198)
        #expect(ProtocolVersion.current >= ProtocolVersion.terminalSnapshot)
    }
}
