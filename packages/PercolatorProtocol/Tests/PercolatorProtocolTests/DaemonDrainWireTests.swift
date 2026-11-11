import Foundation
import Testing
@testable import PercolatorProtocol

/// Wire shapes added in 89 (#494, ADR 0006): `Hello.restartWhenIdle`, `DaemonShutdownParams.whenIdle`, `daemon.cancelDrain`,
/// the `daemon.drain` event, `Snapshot.drain` and `VersionMismatch.drain`.
@Suite(.timeLimit(.minutes(1))) struct DaemonDrainWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(json.utf8))
    }

    private func blockerJSON(_ index: Int) -> String {
        #"{"kind":"turn","sessionID":"h:s\#(index)"}"#
    }

    @Test func blockerGolden() throws {
        let blocker = DrainBlocker(kind: .task, sessionID: Self.session, agentID: Self.agent, title: "build")
        let golden = #"{"agentID":"h:a","kind":"task","sessionID":"h:s","title":"build"}"#
        #expect(try json(blocker) == golden)
        #expect(try decode(DrainBlocker.self, golden) == blocker)
    }

    @Test func turnBlockerOmitsOptionalFields() throws {
        let blocker = DrainBlocker(kind: .turn, sessionID: Self.session)
        #expect(try json(blocker) == #"{"kind":"turn","sessionID":"h:s"}"#)
    }

    @Test func drainGolden() throws {
        let blocker = DrainBlocker(kind: .housekeeping, sessionID: Self.session, agentID: Self.agent)
        let drain = DaemonDrain(action: .quit, blockers: [blocker], blockerCount: 3)
        let golden = #"{"action":"quit","blockerCount":3,"blockers":[{"agentID":"h:a","kind":"housekeeping","sessionID":"h:s"}]}"#
        #expect(try json(drain) == golden)
        #expect(try decode(DaemonDrain.self, golden) == drain)
    }

    @Test func drainEventGolden() throws {
        let drain = DaemonDrain(action: .restart, blockers: [DrainBlocker(kind: .turn, sessionID: Self.session)])
        let envelope = Envelope.event(SequencedEvent(seq: 9, event: .daemonDrain(DaemonDrainEvent(drain: drain))))
        let golden = #"{"event":"daemon.drain","payload":{"drain":{"action":"restart","blockerCount":1,"blockers":[{"kind":"turn","sessionID":"h:s"}]}},"seq":9,"type":"evt"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
    }

    @Test func cancelledDrainEventHasNoDrain() throws {
        let envelope = Envelope.event(SequencedEvent(seq: 10, event: .daemonDrain(DaemonDrainEvent(drain: nil))))
        let golden = #"{"event":"daemon.drain","payload":{},"seq":10,"type":"evt"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
    }

    @Test func cancelDrainRequestGolden() throws {
        let envelope = Envelope.request(id: 7, .daemonCancelDrain)
        let golden = #"{"id":7,"method":"daemon.cancelDrain","type":"req"}"#
        #expect(try json(envelope) == golden)
        #expect(try decode(Envelope.self, golden) == envelope)
    }

    @Test func helloWithRestartWhenIdleGolden() throws {
        let hello = Hello(protocolVersion: 89, clientKind: .cli, restartWhenIdle: true)
        let golden = #"{"clientKind":"cli","protocolVersion":89,"restartWhenIdle":true}"#
        #expect(try json(hello) == golden)
        #expect(try decode(Hello.self, golden) == hello)
    }

    @Test func helloWithoutRestartWhenIdleOmitsIt() throws {
        let hello = Hello(protocolVersion: 89, clientKind: .mac)
        #expect(try json(hello) == #"{"clientKind":"mac","protocolVersion":89}"#)
    }

    @Test func helloWithWrongTypedRestartWhenIdleReadsNil() throws {
        let hello = try decode(Hello.self, #"{"clientKind":"cli","protocolVersion":89,"restartWhenIdle":"yes"}"#)
        #expect(hello.restartWhenIdle == nil)
        #expect(hello.clientKind == .cli)
    }

    @Test func shutdownParamsGolden() throws {
        let params = DaemonShutdownParams(restart: true, whenIdle: true)
        let golden = #"{"restart":true,"whenIdle":true}"#
        #expect(try json(params) == golden)
        #expect(try decode(DaemonShutdownParams.self, golden) == params)
        #expect(params.waitsForIdle)
        #expect(!DaemonShutdownParams().waitsForIdle)
    }

    @Test func shutdownParamsReadEachFieldTolerantly() throws {
        let params = try decode(DaemonShutdownParams.self, #"{"restart":"x","whenIdle":true}"#)
        #expect(params.restart == nil)
        #expect(params.whenIdle == true)
        let other = try decode(DaemonShutdownParams.self, #"{"restart":true,"whenIdle":3}"#)
        #expect(other.restart == true)
        #expect(other.whenIdle == nil)
    }

    @Test func versionMismatchWithMalformedDrainKeepsCounts() throws {
        let mismatch = try decode(
            VersionMismatch.self,
            #"{"daemonVersion":"1.0","protocolVersion":89,"runningTerminals":2,"busyAgents":3,"drain":5}"#
        )
        #expect(mismatch.drain == nil)
        #expect(mismatch.daemonVersion == "1.0")
        #expect(mismatch.protocolVersion == 89)
        #expect(mismatch.runningTerminals == 2)
        #expect(mismatch.busyAgents == 3)
    }

    @Test func versionMismatchCarriesADrain() throws {
        let drain = DaemonDrain(action: .restart, blockers: [DrainBlocker(kind: .turn, sessionID: Self.session)])
        let mismatch = VersionMismatch(daemonVersion: "1.0", protocolVersion: 89, runningTerminals: 1, busyAgents: 1, drain: drain)
        #expect(try decode(VersionMismatch.self, json(mismatch)) == mismatch)
    }

    @Test func snapshotWithMalformedDrainReadsNil() throws {
        let valid = try json(Snapshot(projects: [], sessions: []))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(valid.utf8)) as? [String: Any])
        var malformed = object
        malformed["drain"] = ["action": "restart", "blockers": 5, "blockerCount": "x", "extra": true] as [String: Any]
        let fine = try decode(Snapshot.self, String(decoding: JSONSerialization.data(withJSONObject: malformed), as: UTF8.self))
        // blockers of the wrong type read as none, so the drain itself decodes (and is idle).
        #expect(fine.drain?.blockers.isEmpty == true)
        malformed["drain"] = 5
        let bad = try decode(Snapshot.self, String(decoding: JSONSerialization.data(withJSONObject: malformed), as: UTF8.self))
        #expect(bad.drain == nil)
        #expect(bad.projects.isEmpty)
    }

    @Test func snapshotDrainRoundTrips() throws {
        let drain = DaemonDrain(action: .quit, blockers: [DrainBlocker(kind: .task, sessionID: Self.session, title: "t")])
        let snapshot = Snapshot(projects: [], sessions: [], drain: drain)
        #expect(try decode(Snapshot.self, json(snapshot)).drain == drain)
    }

    @Test func aMalformedBlockerIsDroppedAlone() throws {
        let text = #"{"action":"restart","blockerCount":3,"blockers":[\#(blockerJSON(1)),{"kind":"turn"},5,\#(blockerJSON(2))]}"#
        let drain = try decode(DaemonDrain.self, text)
        #expect(drain.blockers.count == 2)
        #expect(drain.blockers.map(\.sessionID.local) == ["s1", "s2"])
        #expect(drain.blockerCount == 3)
    }

    @Test func moreThanTheCapAreCutButStillCounted() throws {
        let blockers = (0..<40).map(blockerJSON).joined(separator: ",")
        let drain = try decode(DaemonDrain.self, #"{"action":"restart","blockerCount":40,"blockers":[\#(blockers)]}"#)
        #expect(drain.blockers.count == DaemonDrain.maxBlockers)
        #expect(DaemonDrain.maxBlockers == 32)
        #expect(drain.blockerCount == 40)
        #expect(!drain.isIdle)
    }

    @Test func initCutsAndKeepsCountAtLeastTheBlockers() {
        let blockers = (0..<40).map { DrainBlocker(kind: .turn, sessionID: SessionID(host: HostID(rawValue: "h"), local: "s\($0)")) }
        let drain = DaemonDrain(action: .restart, blockers: blockers)
        #expect(drain.blockers.count == 32)
        #expect(drain.blockerCount == 40)
        #expect(DaemonDrain(action: .restart, blockers: [], blockerCount: 0).isIdle)
    }

    @Test(arguments: [#","blockerCount":-1"#, #","blockerCount":"x""#, ""])
    func aBadOrMissingCountReadsAsTheBlockersSent(count: String) throws {
        let drain = try decode(DaemonDrain.self, #"{"action":"quit","blockers":[\#(blockerJSON(1)),\#(blockerJSON(2))]\#(count)}"#)
        #expect(drain.blockerCount == 2)
    }

    @Test func aCountBelowTheBlockersIsRaised() throws {
        let drain = try decode(DaemonDrain.self, #"{"action":"quit","blockerCount":1,"blockers":[\#(blockerJSON(1)),\#(blockerJSON(2))]}"#)
        #expect(drain.blockerCount == 2)
    }

    @Test func anUnknownActionReadsAsRestart() throws {
        #expect(try decode(DaemonDrain.self, #"{"action":"reboot","blockers":[]}"#).action == .restart)
        #expect(try decode(DaemonDrain.self, #"{"action":7,"blockers":[]}"#).action == .restart)
    }

    @Test func anUnknownKindReadsAsUnknown() throws {
        let blocker = try decode(DrainBlocker.self, #"{"kind":"warp","sessionID":"h:s"}"#)
        #expect(blocker.kind == .unknown)
    }

    @Test func aLongTitleIsCut() throws {
        let long = String(repeating: "x", count: 500)
        #expect(DrainBlocker(kind: .task, sessionID: Self.session, title: long).title?.count == DrainBlocker.maxTitleLength)
        let decoded = try decode(DrainBlocker.self, #"{"kind":"task","sessionID":"h:s","title":"\#(long)"}"#)
        #expect(decoded.title?.count == 200)
    }

    @Test func aMalformedDrainInAnEventReadsNil() throws {
        let envelope = try decode(Envelope.self, #"{"event":"daemon.drain","payload":{"drain":"soon"},"seq":1,"type":"evt"}"#)
        #expect(envelope == .event(SequencedEvent(seq: 1, event: .daemonDrain(DaemonDrainEvent(drain: nil)))))
    }
}
