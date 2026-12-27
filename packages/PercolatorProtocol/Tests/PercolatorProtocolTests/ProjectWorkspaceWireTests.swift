import Foundation
import Testing
@testable import PercolatorProtocol

/// #1634 (ADR 0067): `Project.workspaceSessionID` and `project.openWorkspace` (249).
@Suite(.timeLimit(.minutes(1))) struct ProjectWorkspaceWireTests {
    static let host = HostID(rawValue: "h")
    static let workspace = SessionID(host: host, local: "w")
    static let project = Project(
        id: ProjectID(host: host, local: "p"), name: "n", path: "/p", isGitRepository: true, workspaceSessionID: workspace)

    private func session(_ id: SessionID, parent: SessionID? = nil) -> Session {
        Session(
            id: id, projectID: Self.project.id, name: "s", workspace: .root, status: .idle, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), parentID: parent)
    }

    @Test func theFieldRoundTripsOnTheWireAndInTheStoredRow() throws {
        for persists in [false, true] {
            let encoder = PercolatorJSON.encoder()
            if persists { encoder.userInfo[.persistsLegacyProjectSettings] = true }
            let data = try encoder.encode(Self.project)
            let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["workspaceSessionID"] as? String == "h:w")
            #expect(try PercolatorJSON.decoder().decode(Project.self, from: data) == Self.project)
        }
    }

    @Test(arguments: ["", #","workspaceSessionID":null"#, #","workspaceSessionID":7"#, #","workspaceSessionID":"nohost""#])
    func aMissingOrMalformedFieldReadsNil(_ field: String) throws {
        let json = #"{"id":"h:p","name":"n","path":"/p","isGitRepository":true\#(field)}"#
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: Data(json.utf8)).workspaceSessionID == nil)
    }

    @Test func theRequestIsGoldenAndGated() throws {
        let request = Request.projectOpenWorkspace(ProjectTarget(projectID: Self.project.id))
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(Envelope.request(id: 1, request))
        #expect(String(decoding: data, as: UTF8.self) == #"{"id":1,"method":"project.openWorkspace","params":{"projectID":"h:p"},"type":"req"}"#)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .request(id: 1, request))
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 248)?.code == .unsupported)
        #expect(ProtocolFeature.refusal(for: request, peerVersion: 249) == nil)
    }

    /// The sidebar order never places a workspace, also when a stored layout (made while it was ordinary) names it.
    @Test func theSidebarOrderLeavesTheWorkspaceOut() {
        let other = SessionID(host: Self.host, local: "s")
        let sessions = [session(Self.workspace), session(other, parent: Self.workspace)]
        let stored = SidebarLayout(entries: [.project(Self.project.id)], sessionOrder: [Self.project.id: [Self.workspace, other]])
        #expect(stored.effective(projects: [Self.project], sessions: sessions).sessionOrder[Self.project.id] == [other])
        #expect(SidebarLayout.empty.effective(projects: [Self.project], sessions: sessions).sessionOrder[Self.project.id] == [other])
        var plain = Self.project
        plain.workspaceSessionID = nil
        #expect(stored.effective(projects: [plain], sessions: sessions).sessionOrder[plain.id] == [Self.workspace, other])
    }
}
