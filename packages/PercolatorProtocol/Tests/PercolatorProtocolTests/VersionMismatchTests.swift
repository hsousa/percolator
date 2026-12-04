import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct VersionMismatchTests {
    private func decode(_ json: String) throws -> ProtocolError {
        try JSONDecoder().decode(ProtocolError.self, from: Data(json.utf8))
    }

    @Test func roundTripsWithCounts() throws {
        let error = ProtocolError(code: .versionMismatch, message: "m",
            mismatch: VersionMismatch(daemonVersion: "0.1.0", protocolVersion: 25, runningTerminals: 2, busyAgents: 1))
        let back = try JSONDecoder().decode(ProtocolError.self, from: JSONEncoder().encode(error))
        #expect(back == error)
    }

    @Test func anErrorWithoutTheFieldDecodesWithNone() throws {
        #expect(try decode(#"{"code":"versionMismatch","message":"m"}"#).mismatch == nil)
    }

    @Test func anErrorWithoutTheFieldEncodesWithoutTheKey() throws {
        let json = String(decoding: try JSONEncoder().encode(ProtocolError(code: .notFound, message: "m")), as: UTF8.self)
        #expect(!json.contains("mismatch"))
    }

    @Test func negativeCountsDecodeAsUnknown() throws {
        let error = try decode(#"{"code":"versionMismatch","message":"m","mismatch":{"daemonVersion":"1","protocolVersion":25,"runningTerminals":-1,"busyAgents":-3}}"#)
        #expect(error.mismatch?.runningTerminals == nil)
        #expect(error.mismatch?.busyAgents == nil)
        #expect(error.mismatch?.protocolVersion == 25)
    }

    @Test func aMalformedFieldIsDroppedAndTheErrorStillDecodes() throws {
        let error = try decode(#"{"code":"versionMismatch","message":"m","mismatch":"nope"}"#)
        #expect(error.code == .versionMismatch)
        #expect(error.mismatch == nil)
        let missingVersion = try decode(#"{"code":"versionMismatch","message":"m","mismatch":{"daemonVersion":"1"}}"#)
        #expect(missingVersion.mismatch == nil)
    }

    @Test func wrongTypedCountsDecodeAsUnknown() throws {
        let error = try decode(#"{"code":"versionMismatch","message":"m","mismatch":{"daemonVersion":"1","protocolVersion":25,"runningTerminals":"2"}}"#)
        #expect(error.mismatch?.runningTerminals == nil)
        #expect(error.mismatch?.daemonVersion == "1")
    }

    @Test func versionMismatchErrorShapeIsPinned() throws {
        let error = ProtocolError(code: .versionMismatch, message: "m",
            mismatch: VersionMismatch(daemonVersion: "0.1.0", protocolVersion: 26, runningTerminals: 1, busyAgents: 0))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(decoding: try encoder.encode(error), as: UTF8.self)
            == #"{"code":"versionMismatch","message":"m","mismatch":{"busyAgents":0,"daemonVersion":"0.1.0","protocolVersion":26,"runningTerminals":1}}"#)
    }

    /// What a remote connection gets: versions only, no count keys at all (not nulls).
    @Test func versionsOnlyMismatchShapeIsPinned() throws {
        let error = ProtocolError(code: .versionMismatch, message: "m",
            mismatch: VersionMismatch(daemonVersion: "0.1.0", protocolVersion: 26))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(decoding: try encoder.encode(error), as: UTF8.self)
            == #"{"code":"versionMismatch","message":"m","mismatch":{"daemonVersion":"0.1.0","protocolVersion":26}}"#)
    }

    /// `backgroundTasks` (173, #1253): pinned key, omitted when nil, malformed or negative reads unknown.
    @Test func backgroundTasksArePinnedAndTolerant() throws {
        let mismatch = VersionMismatch(daemonVersion: "1", protocolVersion: 173, runningTerminals: 0, busyAgents: 0, backgroundTasks: 2)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(decoding: try encoder.encode(mismatch), as: UTF8.self)
            == #"{"backgroundTasks":2,"busyAgents":0,"daemonVersion":"1","protocolVersion":173,"runningTerminals":0}"#)
        #expect(try JSONDecoder().decode(VersionMismatch.self, from: encoder.encode(mismatch)) == mismatch)
        let older = try decode(#"{"code":"versionMismatch","message":"m","mismatch":{"daemonVersion":"1","protocolVersion":172,"runningTerminals":0,"busyAgents":0}}"#)
        #expect(older.mismatch?.backgroundTasks == nil)
        #expect(older.mismatch?.busyAgents == 0)
        let negative = try decode(#"{"code":"versionMismatch","message":"m","mismatch":{"daemonVersion":"1","protocolVersion":173,"backgroundTasks":-1}}"#)
        #expect(negative.mismatch?.backgroundTasks == nil)
        let wrong = try decode(#"{"code":"versionMismatch","message":"m","mismatch":{"daemonVersion":"1","protocolVersion":173,"backgroundTasks":"1"}}"#)
        #expect(wrong.mismatch?.backgroundTasks == nil)
        #expect(wrong.mismatch?.protocolVersion == 173)
    }
}
