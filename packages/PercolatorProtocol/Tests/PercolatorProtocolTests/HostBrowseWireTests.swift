import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct HostBrowseWireTests {
    static let host = HostID(rawValue: "mac")

    @Test func hostBrowseRoundTripsWithItsMethod() throws {
        for request in [Request.hostBrowse(HostBrowseParams(path: "/Users/me/Code")), .hostBrowse(HostBrowseParams())] {
            #expect(request.method == "host.browse")
            let envelope = Envelope.request(id: 7, request)
            let data = try PercolatorJSON.encoder().encode(envelope)
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
        }
    }

    @Test func hostBrowseWithoutParamsDecodesAsNoPath() throws {
        let json = #"{"type":"req","id":1,"method":"host.browse"}"#
        let envelope = try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8))
        #expect(envelope == .request(id: 1, .hostBrowse(HostBrowseParams())))
    }

    @Test func hostDirectoryRoundTrips() throws {
        let directory = HostDirectory(
            path: "/Users/me/Code", home: "/Users/me", parent: "/Users/me", projectID: ProjectID(host: Self.host, local: "code"),
            repository: HostRepository(path: "/Users/me/Code", projectID: ProjectID(host: Self.host, local: "code")),
            entries: [
                HostEntry(name: "arbor", isRepo: true, projectID: ProjectID(host: Self.host, local: "p")),
                HostEntry(name: "homelab", isRepo: true, hasConfig: true),
                HostEntry(name: "locked", unreadable: true),
            ],
            places: ["/Users/me", "/Users/me/Desktop"],
            projectFolders: [ProjectFolder(path: "/Users/me/Code", count: 2)]
        )
        let envelope = Envelope.response(id: 7, .hostDirectory(directory))
        let data = try PercolatorJSON.encoder().encode(envelope)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == envelope)
    }

    @Test func hostDirectoryWithoutRepositoryDecodesAsNil() throws {
        let json = #"{"path":"/","home":"/Users/me","entries":[],"places":[],"projectFolders":[]}"#
        let directory = try PercolatorJSON.decoder().decode(HostDirectory.self, from: Data(json.utf8))
        #expect(directory.repository == nil)
    }

    @Test func permissionDeniedCodeDecodes() throws {
        let code = try PercolatorJSON.decoder().decode(ProtocolError.Code.self, from: Data(#""permissionDenied""#.utf8))
        #expect(code == .permissionDenied)
    }
}
