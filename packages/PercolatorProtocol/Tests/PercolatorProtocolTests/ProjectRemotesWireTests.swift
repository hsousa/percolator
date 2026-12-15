import Foundation
import Testing
@testable import PercolatorProtocol

/// #1411: `Project.remotes` is live on the wire, lossy, bounded, and never in the project row.
@Suite(.timeLimit(.minutes(1))) struct ProjectRemotesWireTests {
    static let base = #""id":"h:p","isGitRepository":true,"name":"P","path":"/p""#

    func json(_ value: some Encodable, persisted: Bool = false) throws -> String {
        let encoder = PercolatorJSON.encoder()
        if persisted { encoder.userInfo[.persistsLegacyProjectSettings] = true }
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    func decode(_ json: String) throws -> Project {
        try PercolatorJSON.decoder().decode(Project.self, from: Data(json.utf8))
    }

    @Test func remotesArePinnedByGoldenJSON() throws {
        let project = Project(
            id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "P", path: "/p", isGitRepository: true,
            remotes: [GitRemote(name: "origin", url: "git@github.com:o/r.git")])
        let wire = try json(project)
        #expect(wire == #"{\#(Self.base),"remotes":[{"name":"origin","url":"git@github.com:o/r.git"}]}"#)
        #expect(try decode(wire) == project)
    }

    @Test func remotesNeverReachTheProjectRow() throws {
        let project = Project(
            id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "P", path: "/p", isGitRepository: true,
            remotes: [GitRemote(name: "origin", url: "o/r")])
        #expect(try !json(project, persisted: true).contains("remotes"))
    }

    @Test func missingOrMalformedRemotesReadNil() throws {
        #expect(try decode("{\(Self.base)}").remotes == nil)
        #expect(try decode(#"{\#(Self.base),"remotes":"origin"}"#).remotes == nil)
        #expect(try decode(#"{\#(Self.base),"remotes":{"name":"o"}}"#).remotes == nil)
    }

    @Test func badEntriesAreDroppedAndTheRestKept() throws {
        let long = String(repeating: "u", count: GitRemote.maxURLLength + 1)
        let entries = [
            #"{"name":"origin","url":"o/r"}"#, #"{"name":"","url":"o/r"}"#, #"{"name":"x","url":""}"#, #"{"name":"y"}"#,
            #"{"name":"z","url":"\#(long)"}"#, "7", #"{"name":"upstream","url":"u/r","extra":1}"#,
        ]
        let project = try decode(#"{\#(Self.base),"remotes":[\#(entries.joined(separator: ","))]}"#)
        #expect(project.remotes == [GitRemote(name: "origin", url: "o/r"), GitRemote(name: "upstream", url: "u/r")])
    }

    @Test func atMostMaxPerProjectRemotesAreKept() throws {
        let entries = (0..<(GitRemote.maxPerProject + 5)).map { #"{"name":"r\#($0)","url":"o/r\#($0)"}"# }
        let project = try decode(#"{\#(Self.base),"remotes":[\#(entries.joined(separator: ","))]}"#)
        #expect(project.remotes?.count == GitRemote.maxPerProject)
        #expect(project.remotes?.first?.name == "r0")
    }

    @Test func anEmptyListStaysEmpty() throws {
        #expect(try decode(#"{\#(Self.base),"remotes":[]}"#).remotes == [])
    }
}
