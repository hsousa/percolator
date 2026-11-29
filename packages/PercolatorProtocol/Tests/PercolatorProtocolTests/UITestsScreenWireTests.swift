import Foundation
import Testing
@testable import PercolatorProtocol

/// The UI-tests-on-this-screen choice and the user shims request on the wire (154, #1011).
@Suite(.timeLimit(.minutes(1))) struct UITestsScreenWireTests {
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
        #expect(try roundTrip(.request(id: 1, .projectSetUITestsScreen(ProjectUITestsScreenParams(projectID: project, allowed: false))))
            == #"{"id":1,"method":"project.setUITestsScreen","params":{"allowed":false,"projectID":"h:p"},"type":"req"}"#)
        // Nil clears: the key is left out, and a missing key reads as nil.
        #expect(try roundTrip(.request(id: 2, .projectSetUITestsScreen(ProjectUITestsScreenParams(projectID: project, allowed: nil))))
            == #"{"id":2,"method":"project.setUITestsScreen","params":{"projectID":"h:p"},"type":"req"}"#)
        #expect(try roundTrip(.request(id: 3, .hostSetUserShims(HostUserShimsParams(installed: true))))
            == #"{"id":3,"method":"host.setUserShims","params":{"installed":true},"type":"req"}"#)
    }

    @Test func aMalformedRequestFails() {
        #expect(throws: (any Error).self) {
            try decode(Envelope.self, #"{"id":1,"method":"project.setUITestsScreen","params":{"projectID":"h:p","allowed":"yes"},"type":"req"}"#)
        }
        #expect(throws: (any Error).self) {
            try decode(Envelope.self, #"{"id":1,"method":"host.setUserShims","params":{},"type":"req"}"#)
        }
    }

    @Test func theProjectCarriesTheChoiceAndOlderOrMalformedOnesReadNil() throws {
        let base = #""id":"h:p","name":"p","path":"/p","isGitRepository":true"#
        #expect(try decode(Project.self, "{\(base)}").uiTestsScreen == nil)
        #expect(try decode(Project.self, #"{\#(base),"uiTestsScreen":"x"}"#).uiTestsScreen == nil)
        #expect(try decode(Project.self, #"{\#(base),"uiTestsScreen":false}"#).uiTestsScreen == false)
        let project = Project(id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "p", path: "/p", isGitRepository: true, uiTestsScreen: true)
        let data = try PercolatorJSON.encoder().encode(project)
        #expect(String(decoding: data, as: UTF8.self).contains(#""uiTestsScreen":true"#))
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: data).uiTestsScreen == true)
        #expect(!String(decoding: try PercolatorJSON.encoder().encode(Project(id: project.id, name: "p", path: "/p", isGitRepository: true)), as: UTF8.self)
            .contains("uiTestsScreen"))
    }
}
