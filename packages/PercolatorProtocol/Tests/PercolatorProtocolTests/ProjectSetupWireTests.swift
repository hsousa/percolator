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

    // MARK: 276 (#1731)

    @Test func changeGoldens() throws {
        let session = SessionID(host: HostID(rawValue: "mac"), local: "s")
        for (request, expected) in [
            (Request.projectDismissSetupChange(DismissSetupChangeParams(projectID: Self.project, change: "c")),
             #"{"id":1,"method":"project.dismissSetupChange","params":{"change":"c","projectID":"mac:p"},"type":"req"}"#),
            (.projectRecordSetup(RecordSetupParams(sessionID: session, files: ["a"], toolFiles: ["b"])),
             #"{"id":1,"method":"project.recordSetup","params":{"files":["a"],"sessionID":"mac:s","toolFiles":["b"]},"type":"req"}"#),
            (.projectRecordSetup(RecordSetupParams(sessionID: session)), #"{"id":1,"method":"project.recordSetup","params":{"sessionID":"mac:s"},"type":"req"}"#),
        ] {
            #expect(try json(Envelope.request(id: 1, request)) == expected)
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(expected.utf8)) == .request(id: 1, request))
            #expect(ProtocolFeature.all.first { $0.method == request.method }?.since == 276)
        }
    }

    private static let change = ProjectSetupChange(id: "c", files: [ProjectSetupFileChange(path: "a", kind: .replaced, replacement: "b")])

    @Test func onlyTheDismissedChangeIsHidden() {
        var setup = ProjectSetup(change: Self.change)
        #expect(setup.openChange == Self.change)
        setup.dismissedChange = "c"
        #expect(setup.openChange == nil)
        setup.change?.id = "d"
        #expect(setup.openChange?.id == "d")
    }

    /// The record is the daemon's: in its row, never on the wire.
    @Test func theRecordIsPersistedOnly() throws {
        var project = Project(id: Self.project, name: "P", path: "/p", isGitRepository: true)
        project.setup = ProjectSetup(change: Self.change, failure: ProjectSetupFailure(command: "make", session: "S", exitCode: 2), missing: [".env"])
        project.setupRecord = ProjectSetupRecord(
            files: [.init(path: "a", comparesContent: true, state: "x")], copied: [".env": [".env"]], told: "t", reviewing: "c")
        #expect(try !json(project).contains("setupRecord"))
        let encoder = PercolatorJSON.encoder()
        encoder.userInfo[.persistsLegacyProjectSettings] = true
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: encoder.encode(project)) == project)
    }

    @Test(arguments: [
        #"{"change":7,"failure":{"command":"x"},"missing":"a","dismissedChange":[]}"#, #"{"change":{"id":"c","files":[]},"missing":[]}"#,
        #"{"change":{"id":"c","files":[{"kind":"added"}]},"missing":[4]}"#,
    ])
    func aMalformedChangeReadsAsNone(_ raw: String) throws {
        #expect(try PercolatorJSON.decoder().decode(ProjectSetup.self, from: Data(raw.utf8)) == ProjectSetup())
    }

    @Test func aNewerKindOfChangeReadsAsChanged() throws {
        let raw = #"{"change":{"id":"c","files":[{"path":"a","kind":"moved"}]}}"#
        #expect(try PercolatorJSON.decoder().decode(ProjectSetup.self, from: Data(raw.utf8)).change?.files == [ProjectSetupFileChange(path: "a", kind: .changed)])
    }

    @Test func aMalformedRecordReadsAsNothingRecorded() throws {
        let raw = #"{"files":[{"path":1}],"copied":[],"told":3}"#
        #expect(try PercolatorJSON.decoder().decode(ProjectSetupRecord.self, from: Data(raw.utf8)) == ProjectSetupRecord())
    }
}
