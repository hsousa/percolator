import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct ProjectHomeWireTests {
    static let host = HostID(rawValue: "h")
    static let projectID = ProjectID(host: host, local: "p")

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// #893 (ADR 0020): an older peer's or file's `homeSessionID` decodes and is ignored; it is never encoded.
    @Test func anOlderHomeSessionIDIsIgnoredAndNeverEncoded() throws {
        let project = Project(id: Self.projectID, name: "n", path: "/p", isGitRepository: true)
        var json = try object(PercolatorJSON.encoder().encode(project))
        #expect(json["homeSessionID"] == nil)
        json["homeSessionID"] = "h:s"
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try PercolatorJSON.decoder().decode(Project.self, from: data)
        #expect(decoded == project)
        #expect(try object(PercolatorJSON.encoder().encode(decoded))["homeSessionID"] == nil)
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

    /// `Surface.home` is retired (#893): a stored or older peer's Home tab is an unknown surface, kept as it came.
    @Test func aHomeTabDecodesAsAnUnknownSurface() throws {
        let data = Data(#"{"main": [{"kind": "home"}, {"kind": "diff"}]}"#.utf8)
        let layout = try PercolatorJSON.decoder().decode(SessionLayout.self, from: data)
        #expect(layout.main == [.unknown(kind: "home", id: nil), .diff])
        #expect(Surface.unknown(kind: "home", id: nil).isRetiredHome)
        #expect(!Surface.unknown(kind: "home2", id: nil).isRetiredHome)
        #expect(!Surface.settings.isRetiredHome)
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
