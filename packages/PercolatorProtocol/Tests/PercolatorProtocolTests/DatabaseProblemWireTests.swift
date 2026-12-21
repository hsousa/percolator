import Foundation
import Testing
@testable import PercolatorProtocol

/// `Snapshot.databaseProblem` on the wire (216, #1515): optional, and a problem this build can't name is still a problem.
@Suite(.timeLimit(.minutes(1))) struct DatabaseProblemWireTests {
    private func snapshot(_ problem: String) throws -> Snapshot {
        try PercolatorJSON.decoder().decode(Snapshot.self, from: Data(#"{"projects":[],"sessions":[]\#(problem)}"#.utf8))
    }

    @Test(arguments: DatabaseProblem.Reason.allCases) func aSnapshotCarriesIt(reason: DatabaseProblem.Reason) throws {
        let sent = Snapshot(projects: [], sessions: [], databaseProblem: DatabaseProblem(reason: reason, detail: "why"))
        let data = try PercolatorJSON.encoder().encode(sent)
        #expect(try PercolatorJSON.decoder().decode(Snapshot.self, from: data) == sent)
    }

    @Test func anOlderDaemonSendsNoneAndNoneIsOmitted() throws {
        #expect(try snapshot("").databaseProblem == nil)
        let data = try PercolatorJSON.encoder().encode(Snapshot(projects: [], sessions: []))
        #expect(!String(decoding: data, as: UTF8.self).contains("databaseProblem"))
    }

    @Test func anUnknownReasonStillReadsAsAProblem() throws {
        #expect(try snapshot(#","databaseProblem":{"reason":"later","detail":3}"#).databaseProblem == DatabaseProblem(reason: .openFailed))
    }

    @Test func cleaningStripsUnsafeTextAndKeepsAPath() {
        let path = "/" + String(repeating: "a", count: 300)
        #expect(DatabaseProblem(reason: .startedEmpty, detail: "\u{202E}" + path).cleaned == DatabaseProblem(reason: .startedEmpty, detail: path))
        #expect(DatabaseProblem(reason: .newerSchema).cleaned == DatabaseProblem(reason: .newerSchema))
    }

    @Test func aMalformedProblemNeverCostsTheSnapshot() throws {
        #expect(try snapshot(#","databaseProblem":7"#).databaseProblem == nil)
        #expect(try snapshot(#","databaseProblem":{}"#).databaseProblem == nil)
    }
}
