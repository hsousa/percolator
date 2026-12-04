import Foundation
import Testing
@testable import PercolatorProtocol

/// 175 (#1268): a parent's archive asks about its children. `SessionArchiveParams.children` (keep|archive, strict) and
/// `forceChildren` (only true kept); refusals `hasChildren`/`childrenWouldLoseWork` carry `ProtocolError.children`
/// (tolerant: malformed nil, unknown loss dropped).
@Suite(.timeLimit(.minutes(1))) struct ArchiveChildrenWireTests {
    static let parent = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let child = SessionID(host: HostID(rawValue: "h"), local: "c")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ raw: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(raw.utf8))
    }

    @Test func childrenAndForceChildrenArePinnedByGoldenJSON() throws {
        let params = SessionArchiveParams(sessionID: Self.parent, removeWorktree: false, force: false, children: .archive, forceChildren: true)
        let envelope = Envelope.request(id: 4, .sessionArchive(params))
        let raw = try json(envelope)
        #expect(raw == #"{"id":4,"method":"session.archive","params":{"children":"archive","force":false,"forceChildren":true,"removeWorktree":false,"sessionID":"h:s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, raw) == envelope)
        let keep = SessionArchiveParams(sessionID: Self.parent, removeWorktree: false, force: false, children: .keep)
        #expect(try json(keep) == #"{"children":"keep","force":false,"removeWorktree":false,"sessionID":"h:s"}"#)
    }

    @Test func omittedChildrenReadsAsAskAndFalseForceChildrenIsOmitted() throws {
        let params = SessionArchiveParams(sessionID: Self.parent, removeWorktree: false, force: false)
        #expect(params.children == nil && params.forceChildren == nil)
        #expect(try json(params) == #"{"force":false,"removeWorktree":false,"sessionID":"h:s"}"#)
        let decoded = try decode(SessionArchiveParams.self, #"{"force":false,"removeWorktree":false,"sessionID":"h:s"}"#)
        #expect(decoded.children == nil && decoded.forceChildren == nil)
    }

    @Test func anUnknownChildrenValueFailsTheRequest() {
        #expect(throws: (any Error).self) {
            try decode(SessionArchiveParams.self, #"{"children":"orphan","force":false,"removeWorktree":false,"sessionID":"h:s"}"#)
        }
    }

    @Test func theNewCodesAndTheChildListArePinned() throws {
        let error = ProtocolError(
            code: .childrenWouldLoseWork, message: "m",
            children: [ArchiveChild(sessionID: Self.child, name: "Fix", losses: [.unmergedBranch, .uncommitted, .working])]
        )
        let raw = try json(error)
        #expect(raw == #"{"children":[{"losses":["unmergedBranch","uncommitted","working"],"name":"Fix","sessionID":"h:c"}],"code":"childrenWouldLoseWork","message":"m"}"#)
        #expect(try decode(ProtocolError.self, raw) == error)
        let has = ProtocolError(code: .hasChildren, message: "m", children: [ArchiveChild(sessionID: Self.child, name: "Fix")])
        #expect(try json(has) == #"{"children":[{"losses":[],"name":"Fix","sessionID":"h:c"}],"code":"hasChildren","message":"m"}"#)
        #expect(try json(ProtocolError(code: .notFound, message: "m")) == #"{"code":"notFound","message":"m"}"#)
    }

    @Test func aMalformedChildListReadsNilAndNeverFailsTheError() throws {
        let base = #"{"code":"hasChildren","message":"m","children":"#
        #expect(try decode(ProtocolError.self, base + #""x"}"#).children == nil)
        #expect(try decode(ProtocolError.self, base + #"[{"name":"Fix"}]}"#).children == nil)
        #expect(try decode(ProtocolError.self, base + #"[{"sessionID":"h:c","name":3}]}"#).children == nil)
        #expect(try decode(ProtocolError.self, base + #"[]}"#).children == [])
    }

    @Test func anUnknownLossIsDroppedAndAMalformedLossListReadsEmpty() throws {
        let unknown = try decode(ArchiveChild.self, #"{"losses":["uncommitted","eaten"],"name":"Fix","sessionID":"h:c"}"#)
        #expect(unknown.losses == [.uncommitted])
        #expect(try decode(ArchiveChild.self, #"{"losses":"x","name":"Fix","sessionID":"h:c"}"#).losses == [])
        #expect(try decode(ArchiveChild.self, #"{"name":"Fix","sessionID":"h:c"}"#).losses == [])
    }

    @Test func anOlderDaemonsErrorHasNoChildren() throws {
        #expect(try decode(ProtocolError.self, #"{"code":"workspaceDirty","message":"m"}"#).children == nil)
    }
}
