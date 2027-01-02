import Foundation
import Testing
@testable import PercolatorProtocol

/// What was read from a project's files (#902) is kept in the project row and sent (#1729).
@Suite(.timeLimit(.minutes(1))) struct ProjectDetectionTests {
    @Test func isPersistedAndOnTheWire() throws {
        let detected = ProjectDetection(
            name: DetectedName(value: "Goose Alarm", file: "package.json", key: "productName"), icon: DetectedIcon(path: "logo.png", kind: .web))
        let project = Project(id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "p", path: "/p", isGitRepository: true, detected: detected)
        for persisted in [true, false] {
            let encoder = PercolatorJSON.encoder()
            encoder.userInfo[.persistsLegacyProjectSettings] = persisted
            let data = try encoder.encode(project)
            #expect(String(decoding: data, as: UTF8.self).contains(
                #""detected":{"icon":{"kind":"web","path":"logo.png"},"name":{"file":"package.json","key":"productName","value":"Goose Alarm"}}"#))
            #expect(try PercolatorJSON.decoder().decode(Project.self, from: data) == project)
        }
    }

    /// An icon this peer can't read must not make the name look like the person's.
    @Test func aMalformedIconKeepsTheName() throws {
        let json = #"{"icon":{"kind":3},"name":{"value":"n"}}"#
        #expect(try PercolatorJSON.decoder().decode(ProjectDetection.self, from: Data(json.utf8)) == ProjectDetection(name: DetectedName(value: "n")))
    }

    @Test func resetNameGolden() throws {
        let request = Envelope.request(id: 1, .projectResetName(ProjectTarget(projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"))))
        let json = #"{"id":1,"method":"project.resetName","params":{"projectID":"h:p"},"type":"req"}"#
        #expect(String(decoding: try PercolatorJSON.encoder().encode(request), as: UTF8.self) == json)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == request)
        #expect(ProtocolFeature.all.first { $0.method == "project.resetName" }?.since == 274)
    }

    @Test(arguments: ["", #","detected":3"#, #","detected":{"name":"x"}"#])
    func missingOrMalformedReadsAsNotLookedFor(field: String) throws {
        let json = #"{"id":"h:p","name":"p","path":"/p","isGitRepository":true\#(field)}"#
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: Data(json.utf8)).detected == nil)
    }
}
