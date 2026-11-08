import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct ProjectHomeWireTests {
    static let host = HostID(rawValue: "h")
    static let projectID = ProjectID(host: host, local: "p")

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func projectWithoutHomeSessionIDDecodesAsNil() throws {
        let project = Project(id: Self.projectID, name: "n", path: "/p", isGitRepository: false)
        var json = try object(PercolatorJSON.encoder().encode(project))
        json.removeValue(forKey: "homeSessionID")
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try PercolatorJSON.decoder().decode(Project.self, from: data)
        #expect(decoded.homeSessionID == nil)
        #expect(decoded == project)
    }

    @Test func projectHomeSessionIDRoundTrips() throws {
        let home = SessionID(host: Self.host, local: "s")
        let project = Project(id: Self.projectID, name: "n", path: "/p", isGitRepository: true, homeSessionID: home)
        let data = try PercolatorJSON.encoder().encode(project)
        #expect(try PercolatorJSON.decoder().decode(Project.self, from: data).homeSessionID == home)
    }

    @Test func settingsSurfaceEncodesAsKindOnly() throws {
        let data = try PercolatorJSON.encoder().encode(Surface.settings)
        let json = try object(data)
        #expect(json["kind"] as? String == "settings")
        #expect(json.count == 1)
        #expect(try PercolatorJSON.decoder().decode(Surface.self, from: data) == .settings)
        #expect(Surface.settings.id == "settings")
    }

    @Test func projectRenameRoundTripsWithItsMethod() throws {
        let request = Request.projectRename(ProjectRenameParams(projectID: Self.projectID, name: "New"))
        #expect(request.method == "project.rename")
        let envelope = Envelope.request(id: 3, request)
        let data = try PercolatorJSON.encoder().encode(envelope)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
    }

    @Test func homeSurfaceEncodesAsKindOnly() throws {
        let data = try PercolatorJSON.encoder().encode(Surface.home)
        let json = try object(data)
        #expect(json["kind"] as? String == "home")
        #expect(json.count == 1)
        #expect(try PercolatorJSON.decoder().decode(Surface.self, from: data) == .home)
        #expect(Surface.home.id == "home")
    }

    @Test func aLayoutHoldingHomeRoundTrips() throws {
        let layout = SessionLayout(main: [.home, .diff], side: [.settings], sideCollapsed: false)
        let data = try PercolatorJSON.encoder().encode(layout)
        let decoded = try PercolatorJSON.decoder().decode(SessionLayout.self, from: data)
        #expect(decoded == layout)
        #expect(decoded.main.first == .home)
    }

    @Test func homeSurfaceSurvivesReconcile() {
        let session = Session(
            id: SessionID(host: Self.host, local: "s"), projectID: Self.projectID, name: "n", workspace: .root,
            status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
        let layout = SessionLayout(main: [.home])
        #expect(layout.reconciled(from: session, to: session).main == [.home])
    }

    @Test func sessionUnarchiveRoundTripsWithItsMethod() throws {
        let request = Request.sessionUnarchive(SessionTarget(sessionID: SessionID(host: Self.host, local: "s")))
        #expect(request.method == "session.unarchive")
        let envelope = Envelope.request(id: 4, request)
        let data = try PercolatorJSON.encoder().encode(envelope)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
    }

    @Test func worktreeMissingCodeDecodes() throws {
        let code = try PercolatorJSON.decoder().decode(ProtocolError.Code.self, from: Data(#""worktreeMissing""#.utf8))
        #expect(code == .worktreeMissing)
    }
}
