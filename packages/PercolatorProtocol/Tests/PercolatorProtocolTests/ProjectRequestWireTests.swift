import Foundation
import Testing
@testable import PercolatorProtocol

/// 279 (#1732, ADR 0078): agents asking for projects.
@Suite(.timeLimit(.minutes(1))) struct ProjectRequestWireTests {
    private let host = HostID(rawValue: "mac")

    private func golden(_ envelope: Envelope, _ json: String) throws {
        #expect(String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self) == json)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == envelope)
    }

    @Test func goldens() throws {
        let session = SessionID(host: host, local: "s")
        try golden(
            .request(id: 1, .sessionRequestProject(ProjectRequestParams(sessionID: session, kind: .clone, url: "a/b", space: "Work", reason: "why"))),
            #"{"id":1,"method":"session.requestProject","params":{"kind":"clone","reason":"why","sessionID":"mac:s","space":"Work","url":"a/b"},"type":"req"}"#)
        try golden(
            .request(id: 2, .sessionAnswerProjectRequest(ProjectRequestAnswerParams(
                sessionID: session, requestID: "r", answer: .allow, name: "n", space: SpaceID(host: host, local: "w"), parent: "~/Work", git: true))),
            #"{"id":2,"method":"session.answerProjectRequest","params":{"answer":"allow","git":true,"name":"n","parent":"~/Work","requestID":"r","sessionID":"mac:s","space":"mac:w"},"type":"req"}"#)
        for method in ["session.requestProject", "session.answerProjectRequest"] {
            #expect(ProtocolFeature.all.first { $0.method == method }?.since == 279)
        }
    }

    private func requests(_ json: String) throws -> [ProjectRequest]? {
        let session = #"{"agents":[],"createdAt":"1970-01-01T00:00:00Z","id":"mac:s","lastActivityAt":"1970-01-01T00:00:00Z","name":"n","projectID":"mac:p","projectRequests":\#(json),"status":"idle","workspace":{"root":{}}}"#
        return try PercolatorJSON.decoder().decode(Session.self, from: Data(session.utf8)).projectRequests
    }

    private func entry(_ fields: String) -> String { #"{"id":"r","requestedAt":"1970-01-01T00:00:00Z",\#(fields)}"# }

    /// A request this build can't show, or that doesn't say what it is for, never shows half of it nor takes the session along.
    @Test func aBadRequestIsDroppedAlone() throws {
        let good = entry(#""kind":"folder","path":"/p","state":"pending","reason":"r""#)
        for bad in [
            entry(#""kind":"transplant","path":"/p","state":"pending""#), entry(#""kind":"clone","path":"/p","state":"pending""#),
            entry(#""kind":"create","state":"pending""#), entry(#""kind":"folder","path":7,"state":"pending""#), entry(#""kind":"folder","path":"/p""#), "7",
        ] {
            #expect(try requests("[\(bad),\(good)]")?.map(\.path) == ["/p"], "\(bad)")
            #expect(try requests("[\(bad)]") == nil)
        }
        #expect(try requests("7") == nil)
    }

    @Test func theRestIsTolerant() throws {
        let odd = try #require(try requests("[\(entry(#""kind":"folder","path":"/p","state":"paused","space":7,"risk":"volcano","failure":7"#))]")?.first)
        let answered = try #require(try requests("[\(entry(#""kind":"folder","path":"/p","state":"answered","projectID":"mac:p""#))]")?.first)
        #expect(answered.state == .answered && !answered.isPending && answered.projectID?.local == "p")
        #expect(odd.state == .working && !odd.isPending && odd.space == nil && odd.risk == .unknown && odd.failure == nil && odd.reason.isEmpty)
    }
}
