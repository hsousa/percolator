import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct DiffWireTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")

    static let summary = DiffSummary(
        sessionID: session, revision: 3, base: "a1b2c3d",
        files: [
            DiffFileSummary(path: "Sources/A.swift", oldPath: nil, status: .modified, additions: 4, deletions: 1, isBinary: false, tooLarge: false, hash: "h1"),
            DiffFileSummary(path: "New.swift", oldPath: "Old.swift", status: .renamed, additions: 0, deletions: 0, isBinary: false, tooLarge: false, hash: "h2"),
        ],
        truncated: false
    )

    @Test func summaryRoundTrips() throws {
        let data = try PercolatorJSON.encoder().encode(Self.summary)
        #expect(try PercolatorJSON.decoder().decode(DiffSummary.self, from: data) == Self.summary)
    }

    @Test func summaryTolerantDecoding() throws {
        let json = #"{"sessionID":"h:s","files":[{"path":"a","status":"somethingNew","hash":"x"}]}"#
        let summary = try PercolatorJSON.decoder().decode(DiffSummary.self, from: Data(json.utf8))
        #expect(summary.revision == 0)
        #expect(summary.truncated == false)
        #expect(summary.base == nil)
        #expect(summary.files.first?.status == .modified)
        #expect(summary.files.first?.additions == 0)
        #expect(summary.files.first?.isBinary == false)
    }

    @Test func sameContentIgnoresRevision() {
        var other = Self.summary
        other.revision = 99
        #expect(Self.summary.sameContent(as: other))
        other.files[0].hash = "changed"
        #expect(!Self.summary.sameContent(as: other))
    }

    @Test func fileRoundTripsAndToleratesUnknownLineKinds() throws {
        let file = DiffFile(
            sessionID: Self.session, path: "A.swift", hash: "h1", isBinary: false, tooLarge: false,
            hunks: [DiffHunk(
                header: "@@ -1,2 +1,2 @@ func a()", oldStart: 1, oldCount: 2, newStart: 1, newCount: 2,
                lines: [
                    DiffHunkLine(kind: .context, oldNumber: 1, newNumber: 1, text: "let a = 1"),
                    DiffHunkLine(kind: .removed, oldNumber: 2, newNumber: nil, text: "let b = 2"),
                    DiffHunkLine(kind: .added, oldNumber: nil, newNumber: 2, text: "let b = 3"),
                ]
            )]
        )
        let data = try PercolatorJSON.encoder().encode(file)
        #expect(try PercolatorJSON.decoder().decode(DiffFile.self, from: data) == file)
        let json = #"{"kind":"weird","text":"x"}"#
        #expect(try PercolatorJSON.decoder().decode(DiffHunkLine.self, from: Data(json.utf8)).kind == .context)
    }

    @Test func diffEnvelopeRoundTripsWithType() throws {
        let envelope = Envelope.diff(Self.summary)
        let data = try PercolatorJSON.encoder().encode(envelope)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(json?["type"] as? String == "diff")
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
    }

    @Test func newRequestsRoundTrip() throws {
        let agent = AgentID(host: Self.host, local: "a")
        let project = ProjectID(host: Self.host, local: "p")
        let requests: [Request] = [
            .sessionMarkSeen(SessionTarget(sessionID: Self.session)),
            .diffSubscribe(SessionTarget(sessionID: Self.session)),
            .diffUnsubscribe(SessionTarget(sessionID: Self.session)),
            .diffFile(DiffFileParams(sessionID: Self.session, path: "A.swift")),
            .agentOpenInTerminal(OpenInTerminalParams(agentID: agent, interrupt: true, cols: 100, rows: 30)),
            .agentReturnToRendered(AgentTarget(agentID: agent)),
            .projectUpdateSetting(UpdateProjectSettingParams(projectID: project, key: .tint, user: .set(.string("#112233")))),
            .projectUpdateSetting(UpdateProjectSettingParams(projectID: project, key: .tint, user: .remove)),
        ]
        for request in requests {
            let envelope = Envelope.request(id: 7, request)
            let data = try PercolatorJSON.encoder().encode(envelope)
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
        }
    }

    @Test func newResponsesRoundTrip() throws {
        let file = DiffFile(sessionID: Self.session, path: "A", hash: "h", isBinary: true, tooLarge: false, hunks: [])
        for response in [Response.diffSummary(Self.summary), .diffFile(file)] {
            let envelope = Envelope.response(id: 2, response)
            let data = try PercolatorJSON.encoder().encode(envelope)
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
        }
    }

    @Test func newErrorCodesRoundTripAndUnknownCodesStayTolerant() throws {
        for code in [ProtocolError.Code.notAGitRepo, .turnActive, .inTerminal, .invalidTint, .invalidBranchName] {
            let data = try PercolatorJSON.encoder().encode(ProtocolError(code: code, message: "m"))
            #expect(try PercolatorJSON.decoder().decode(ProtocolError.self, from: data).code == code)
        }
        let unknown = try PercolatorJSON.decoder().decode(ProtocolError.self, from: Data(#"{"code":"futureThing","message":"m"}"#.utf8))
        #expect(unknown.code == .internalError)
    }
}
