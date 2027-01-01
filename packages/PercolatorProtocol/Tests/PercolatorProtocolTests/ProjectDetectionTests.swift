import Foundation
import Testing
@testable import PercolatorProtocol

/// What was read from a project's files (#902) is kept in the project row and never sent.
@Suite(.timeLimit(.minutes(1))) struct ProjectDetectionTests {
    @Test func isPersistedButNeverOnTheWire() throws {
        let detected = ProjectDetection(
            name: DetectedName(value: "Goose Alarm", file: "package.json", key: "productName"), icon: DetectedIcon(path: "logo.png", kind: .web))
        let project = Project(id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "p", path: "/p", isGitRepository: true, detected: detected)
        #expect(!String(decoding: try PercolatorJSON.encoder().encode(project), as: UTF8.self).contains("detected"))
        let encoder = PercolatorJSON.encoder()
        encoder.userInfo[.persistsLegacyProjectSettings] = true
        let stored = try encoder.encode(project)
        #expect(String(decoding: stored, as: UTF8.self).contains(
            #""detected":{"icon":{"kind":"web","path":"logo.png"},"name":{"file":"package.json","key":"productName","value":"Goose Alarm"}}"#))
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: stored) == project)
    }

    @Test(arguments: ["", #","detected":3"#, #","detected":{"name":"x"}"#])
    func missingOrMalformedReadsAsNotLookedFor(field: String) throws {
        let json = #"{"id":"h:p","name":"p","path":"/p","isGitRepository":true\#(field)}"#
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: Data(json.utf8)).detected == nil)
    }
}
