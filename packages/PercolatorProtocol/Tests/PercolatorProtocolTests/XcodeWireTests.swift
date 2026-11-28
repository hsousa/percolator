import Foundation
import Testing
@testable import PercolatorProtocol

/// The Xcode choice on the wire (151, #1066, ADR 0031).
@Suite(.timeLimit(.minutes(1))) struct XcodeWireTests {
    static let install = XcodeInstall(
        path: "/Applications/Xcode-27.3-beta-2.app", version: "27.3", build: "27D5010b", beta: true, betaNumber: 2, selected: true)

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    private func roundTrip(_ envelope: Envelope) throws -> String {
        let data = try PercolatorJSON.encoder().encode(envelope)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
        return String(decoding: data, as: UTF8.self)
    }

    @Test func theRequestsHaveTheirMethodsAndParams() throws {
        let project = ProjectID(host: HostID(rawValue: "h"), local: "p")
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        #expect(try roundTrip(.request(id: 1, .projectSetXcode(ProjectXcodeParams(projectID: project, xcode: "27.2"))))
            == #"{"id":1,"method":"project.setXcode","params":{"projectID":"h:p","xcode":"27.2"},"type":"req"}"#)
        // Nil clears: the key is left out, and a missing key reads as nil.
        #expect(try roundTrip(.request(id: 2, .sessionSetXcode(SessionXcodeParams(sessionID: session, xcode: nil))))
            == #"{"id":2,"method":"session.setXcode","params":{"sessionID":"h:s"},"type":"req"}"#)
        #expect(try roundTrip(.request(id: 3, .xcodeList)) == #"{"id":3,"method":"xcode.list","type":"req"}"#)
    }

    @Test func aMalformedSetterFailsTheRequest() throws {
        #expect(throws: (any Error).self) {
            try decode(Envelope.self, #"{"id":1,"method":"session.setXcode","params":{"sessionID":"h:s","xcode":27},"type":"req"}"#)
        }
    }

    @Test func theListCarriesEveryInstall() throws {
        let list = XcodeList(xcodes: [Self.install])
        let encoded = try json(list)
        #expect(encoded == #"{"xcodes":[{"beta":true,"betaNumber":2,"build":"27D5010b","path":"/Applications/Xcode-27.3-beta-2.app","selected":true,"version":"27.3"}]}"#)
        #expect(try roundTrip(.response(id: 1, .xcodes(list))).contains(#""kind":"xcodes""#))
    }

    @Test func aBadInstallDropsItselfAndOptionalFieldsAreTolerant() throws {
        let list = try decode(XcodeList.self, #"""
            {"xcodes":[{"path":"/a.app"},{"path":"/b.app","version":"27.2","build":"27C5050","beta":"no","betaNumber":"x","selected":1}],"new":1}
            """#)
        #expect(list.xcodes == [XcodeInstall(path: "/b.app", version: "27.2", build: "27C5050")])
        #expect(try decode(XcodeList.self, "{}").xcodes == [])
        #expect(try decode(XcodeList.self, #"{"xcodes":4}"#).xcodes == [])
    }

    @Test func projectAndSessionCarryTheChoiceAndOlderOrMalformedOnesReadNil() throws {
        let projectBase = #""id":"h:p","name":"p","path":"/p","isGitRepository":true"#
        #expect(try decode(Project.self, "{\(projectBase)}").xcode == nil)
        #expect(try decode(Project.self, #"{\#(projectBase),"xcode":7}"#).xcode == nil)
        #expect(try decode(Project.self, #"{\#(projectBase),"xcode":"27.2"}"#).xcode == "27.2")
        let project = Project(id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "p", path: "/p", isGitRepository: true, xcode: "27")
        #expect(try json(project).contains(#""xcode":"27""#))
        // `project.json` keeps it too.
        let encoder = PercolatorJSON.encoder()
        encoder.userInfo[.persistsLegacyProjectSettings] = true
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: encoder.encode(project)).xcode == "27")

        let session = Session(
            id: SessionID(host: HostID(rawValue: "h"), local: "s"), projectID: project.id, name: "s", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
        let plain = try json(session)
        #expect(!plain.contains("xcode"))
        #expect(try decode(Session.self, plain).xcode == nil)
        var chosen = session
        chosen.xcode = "27C5050"
        #expect(try decode(Session.self, json(chosen)).xcode == "27C5050")
        let malformed = plain.replacingOccurrences(of: #""name":"s""#, with: #""name":"s","xcode":[1]"#)
        #expect(try decode(Session.self, malformed) == session)
    }
}
