import Foundation
import Testing
@testable import PercolatorProtocol

@Suite struct ProjectHomeWireTests {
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
}
