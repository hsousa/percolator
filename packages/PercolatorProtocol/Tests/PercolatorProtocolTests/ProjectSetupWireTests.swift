import Foundation
import Testing
@testable import PercolatorProtocol

/// #1383: `Project.setup`, `ProjectSettings.isConfigured` and the three setup requests.
@Suite(.timeLimit(.minutes(1))) struct ProjectSetupWireTests {
    private static let project = ProjectID(host: HostID(rawValue: "mac"), local: "p")

    private func json(_ value: some Encodable) throws -> String {
        String(decoding: try PercolatorJSON.encoder().encode(value), as: UTF8.self)
    }

    @Test func requestGoldens() throws {
        let target = ProjectTarget(projectID: Self.project)
        let goldens: [(Request, String)] = [
            (.projectSetUp(target), #"{"id":1,"method":"project.setUp","params":{"projectID":"mac:p"},"type":"req"}"#),
            (.projectDismissSetup(target), #"{"id":1,"method":"project.dismissSetup","params":{"projectID":"mac:p"},"type":"req"}"#),
            (.projectTestSetup(SessionTarget(sessionID: SessionID(host: HostID(rawValue: "mac"), local: "s"))),
             #"{"id":1,"method":"project.testSetup","params":{"sessionID":"mac:s"},"type":"req"}"#),
        ]
        for (request, golden) in goldens {
            #expect(try json(Envelope.request(id: 1, request)) == golden)
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(golden.utf8)) == .request(id: 1, request))
            #expect(!ProtocolFeature.isSupported(method: request.method, byPeer: 271))
            #expect(ProtocolFeature.isSupported(method: request.method, byPeer: 272))
        }
    }

    @Test func theTestsAnswerSurvivesTheWire() throws {
        let test = ProjectSetupTest(passed: false, exitCode: 7, timedOut: true, seconds: 2.5, copied: [".env"], problems: ["x"], output: "no")
        let answer = Envelope.response(id: 3, .projectSetupTest(test))
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(answer)) == answer)
    }

    @Test func aProjectKeepsItsSetupAndAnOlderOneHasNone() throws {
        var project = Project(id: Self.project, name: "P", path: "/p", isGitRepository: true)
        #expect(try !json(project).contains("setup"))
        project.setup = ProjectSetup(dismissed: true, agentID: AgentID(host: HostID(rawValue: "mac"), local: "a"), answered: true)
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: PercolatorJSON.encoder().encode(project)) == project)
    }

    /// Hostile or newer fields never fail the project, and never read as the person having answered.
    @Test(arguments: [#"7"#, #"{"answered":"yes","dismissed":3,"agentID":[]}"#, #"{}"#])
    func aMalformedSetupReadsAsNothingDone(_ raw: String) throws {
        let text = #"{"id":"mac:p","name":"P","path":"/p","isGitRepository":true,"setup":\#(raw)}"#
        let project = try PercolatorJSON.decoder().decode(Project.self, from: Data(text.utf8))
        #expect(project.setup == nil || project.setup == ProjectSetup())
    }

    @Test func whetherAProjectIsConfiguredIsTolerant() throws {
        let configured = ProjectSettings(isConfigured: true)
        #expect(try PercolatorJSON.decoder().decode(ProjectSettings.self, from: PercolatorJSON.encoder().encode(configured)) == configured)
        for raw in [#"{"entries":{}}"#, #"{"entries":{},"isConfigured":"no"}"#] {
            #expect(try PercolatorJSON.decoder().decode(ProjectSettings.self, from: Data(raw.utf8)).isConfigured == nil)
        }
    }
}
