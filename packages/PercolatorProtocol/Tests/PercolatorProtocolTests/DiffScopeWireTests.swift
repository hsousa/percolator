import Foundation
@testable import PercolatorProtocol
import Testing

/// 166 (#1154): diff scopes, the commit list, `diff.commit` and `Session.startHead`.
@Suite(.timeLimit(.minutes(1))) struct DiffScopeWireTests {
    static func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    static func encoded(_ value: some Encodable) throws -> String {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static let session = SessionID(host: HostID(rawValue: "studio"), local: "s1")
    static let sha = "0123456789abcdef0123456789abcdef01234567"

    // MARK: Subscribe

    @Test func subscribeWithAScopeIsGolden() throws {
        let request = Envelope.request(id: 4, .diffSubscribe(DiffSubscribeParams(sessionID: Self.session, scope: .uncommitted)))
        let json = #"{"id":4,"method":"diff.subscribe","params":{"scope":"uncommitted","sessionID":"studio:s1"},"type":"req"}"#
        #expect(try Self.encoded(request) == json)
        #expect(try Self.decode(Envelope.self, json) == request)
    }

    @Test func subscribeWithoutAScopeIsTheOlderSessionTarget() throws {
        let request = Envelope.request(id: 4, .diffUnsubscribe(DiffSubscribeParams(sessionID: Self.session)))
        let json = #"{"id":4,"method":"diff.unsubscribe","params":{"sessionID":"studio:s1"},"type":"req"}"#
        #expect(try Self.encoded(request) == json)
        #expect(try Self.decode(Envelope.self, json) == request)
    }

    @Test func anUnknownScopeFailsTheRequest() {
        #expect(throws: (any Error).self) {
            try Self.decode(DiffSubscribeParams.self, #"{"scope":"staged","sessionID":"studio:s1"}"#)
        }
    }

    // MARK: Commit

    @Test func commitRequestIsGolden() throws {
        let request = Envelope.request(id: 5, .diffCommit(DiffCommitParams(sessionID: Self.session, sha: Self.sha)))
        let json = #"{"id":5,"method":"diff.commit","params":{"sessionID":"studio:s1","sha":"\#(Self.sha)"},"type":"req"}"#
        #expect(try Self.encoded(request) == json)
        #expect(try Self.decode(Envelope.self, json) == request)
    }

    @Test(arguments: [
        "HEAD", "0123456", "0123456789ABCDEF0123456789ABCDEF01234567", "--output=x", "0123456789abcdef0123456789abcdef0123456g",
        "0123456789abcdef0123456789abcdef01234567..HEAD",
    ])
    func aCommitRequestTakesOnlyAFullCommitID(sha: String) {
        #expect(throws: (any Error).self) {
            try Self.decode(DiffCommitParams.self, #"{"sessionID":"studio:s1","sha":"\#(sha)"}"#)
        }
        #expect(throws: (any Error).self) {
            try Self.decode(DiffFileParams.self, #"{"commit":"\#(sha)","path":"a","sessionID":"studio:s1"}"#)
        }
    }

    @Test func aSHA256CommitIDIsValid() {
        #expect(DiffCommit.isValidSHA(String(repeating: "f", count: 64)))
        #expect(!DiffCommit.isValidSHA(String(repeating: "f", count: 41)))
        #expect(DiffCommit(sha: Self.sha, subject: "x").id == Self.sha)
    }

    // MARK: File and blob

    @Test func fileParamsCarryTheirSource() throws {
        let scoped = DiffFileParams(sessionID: Self.session, path: "a", scope: .uncommitted)
        #expect(try Self.encoded(scoped) == #"{"path":"a","scope":"uncommitted","sessionID":"studio:s1"}"#)
        let commit = DiffFileParams(sessionID: Self.session, path: "a", commit: Self.sha)
        let json = #"{"commit":"\#(Self.sha)","path":"a","sessionID":"studio:s1"}"#
        #expect(try Self.encoded(commit) == json)
        #expect(try Self.decode(DiffFileParams.self, json) == commit)
        #expect(try Self.encoded(DiffFileParams(sessionID: Self.session, path: "a")) == #"{"path":"a","sessionID":"studio:s1"}"#)
    }

    @Test func blobParamsCarryTheirSource() throws {
        let params = DiffBlobParams(sessionID: Self.session, path: "a", side: .current, commit: Self.sha)
        let json = #"{"commit":"\#(Self.sha)","path":"a","sessionID":"studio:s1","side":"current"}"#
        #expect(try Self.encoded(params) == json)
        #expect(try Self.decode(DiffBlobParams.self, json) == params)
    }

    @Test func aScopeAndACommitTogetherFail() {
        #expect(throws: (any Error).self) {
            try Self.decode(DiffFileParams.self, #"{"commit":"\#(Self.sha)","path":"a","scope":"session","sessionID":"studio:s1"}"#)
        }
        #expect(throws: (any Error).self) {
            try Self.decode(DiffBlobParams.self, #"{"commit":"\#(Self.sha)","path":"a","scope":"session","sessionID":"studio:s1","side":"base"}"#)
        }
        #expect(throws: (any Error).self) {
            try Self.decode(DiffBlobParams.self, #"{"path":"a","scope":"staged","sessionID":"studio:s1","side":"base"}"#)
        }
    }

    // MARK: Summary

    @Test func summaryWithCommitsIsGolden() throws {
        let summary = DiffSummary(
            sessionID: Self.session, revision: 2, base: "0123456", files: [], truncated: false, scope: .uncommitted,
            commits: [DiffCommit(sha: Self.sha, subject: "Fix it")], commitsTruncated: true
        )
        let json = #"{"base":"0123456","commits":[{"sha":"\#(Self.sha)","subject":"Fix it"}],"commitsTruncated":true,"files":[],"#
            + #""revision":2,"scope":"uncommitted","sessionID":"studio:s1","truncated":false}"#
        #expect(try Self.encoded(summary) == json)
        #expect(try Self.decode(DiffSummary.self, json) == summary)
    }

    @Test func aSummaryOmitsWhatItDoesNotHave() throws {
        let summary = DiffSummary(sessionID: Self.session, revision: 1, base: nil, files: [], truncated: false, commits: [])
        #expect(try Self.encoded(summary) == #"{"files":[],"revision":1,"sessionID":"studio:s1","truncated":false}"#)
    }

    @Test func malformedSummaryFieldsDecodeAsAbsent() throws {
        let json = #"{"commit":"HEAD","commits":[{"sha":"nope","subject":"x"},{"sha":"\#(Self.sha)"},7],"commitsTruncated":"yes","#
            + #""files":[],"revision":1,"scope":"staged","sessionID":"studio:s1","truncated":false}"#
        let summary = try Self.decode(DiffSummary.self, json)
        #expect(summary.scope == nil)
        #expect(summary.commit == nil)
        #expect(summary.commits == [DiffCommit(sha: Self.sha, subject: "")])
        #expect(summary.commitsTruncated == nil)
    }

    @Test func aChangedCommitListIsNewContent() {
        let before = DiffSummary(sessionID: Self.session, revision: 1, base: "b", files: [], truncated: false)
        var after = before
        after.revision = 2
        #expect(after.sameContent(as: before))
        after.commits = [DiffCommit(sha: Self.sha, subject: "x")]
        #expect(!after.sameContent(as: before))
    }

    // MARK: Session

    @Test func sessionStartHeadRoundTrips() throws {
        let session = Session(
            id: Self.session, projectID: ProjectID(host: HostID(rawValue: "studio"), local: "p"), name: "n", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), startHead: Self.sha
        )
        let data = try PercolatorJSON.encoder().encode(session)
        #expect(String(decoding: data, as: UTF8.self).contains(#""startHead":"\#(Self.sha)""#))
        #expect(try PercolatorJSON.decoder().decode(Session.self, from: data).startHead == Self.sha)
    }

    @Test(arguments: [#""startHead":"HEAD","#, #""startHead":7,"#, ""])
    func aMalformedOrMissingStartHeadDecodesNil(field: String) throws {
        let json = #"{\#(field)"id":"studio:s1","projectID":"studio:p","name":"n","workspace":{"root":{}},"status":"idle","agents":[],"#
            + #""createdAt":"1970-01-01T00:00:00.000Z","lastActivityAt":"1970-01-01T00:00:00.000Z"}"#
        #expect(try Self.decode(Session.self, json).startHead == nil)
    }

    @Test func aTargetMapsToARequestsScopeAndCommit() {
        #expect(DiffTarget(scope: nil, commit: nil) == .live(.session))
        #expect(DiffTarget(scope: .uncommitted, commit: nil) == .live(.uncommitted))
        #expect(DiffTarget(scope: nil, commit: Self.sha) == .commit(Self.sha))
        #expect(DiffTarget.live(.session).scope == nil)
        #expect(DiffTarget.live(.uncommitted).scope == .uncommitted)
        #expect(DiffTarget.commit(Self.sha).scope == nil)
        #expect(DiffTarget.commit(Self.sha).commit == Self.sha)
        #expect(DiffTarget.live(.uncommitted).commit == nil)
    }
}
