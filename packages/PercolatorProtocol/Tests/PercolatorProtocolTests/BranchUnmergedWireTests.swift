import Foundation
import Testing
@testable import PercolatorProtocol

/// 98 (#656): `session.archive` refuses an unmerged branch as `branchUnmerged`; `workspaceDirty` is uncommitted changes only.
@Suite(.timeLimit(.minutes(1))) struct BranchUnmergedWireTests {
    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode(_ raw: String) throws -> ProtocolError {
        try PercolatorJSON.decoder().decode(ProtocolError.self, from: Data(raw.utf8))
    }

    @Test func branchUnmergedRoundTrips() throws {
        let error = ProtocolError(code: .branchUnmerged, message: "fix's branch fix has unmerged commits")
        #expect(try json(error) == #"{"code":"branchUnmerged","message":"fix's branch fix has unmerged commits"}"#)
        #expect(try decode(json(error)) == error)
    }

    @Test func itIsACodeOfItsOwnBesideWorkspaceDirty() throws {
        #expect(try decode(#"{"code":"workspaceDirty","message":"m"}"#).code == .workspaceDirty)
        #expect(try decode(#"{"code":"branchUnmerged","message":"m"}"#).code == .branchUnmerged)
    }

    /// What a peer without the code does with it: never a failed envelope.
    @Test func aCodeThePeerDoesNotKnowDecodesAsInternalError() throws {
        #expect(try decode(#"{"code":"branchUnmergedLater","message":"m"}"#) == ProtocolError(code: .internalError, message: "m"))
    }
}
