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

    @Test func theSpaceIsOnTheWireAndAMalformedOneReadsNil() throws {
        let params = HostBrowseParams(space: SpaceID(host: Self.host, local: "work"))
        let data = try PercolatorJSON.encoder().encode(Envelope.request(id: 1, .hostBrowse(params)))
        #expect(String(decoding: data, as: UTF8.self) == #"{"id":1,"method":"host.browse","params":{"space":"mac:work"},"type":"req"}"#)
        let malformed = try PercolatorJSON.decoder().decode(HostBrowseParams.self, from: Data(#"{"path":"/x","space":7}"#.utf8))
        #expect(malformed == HostBrowseParams(path: "/x"))
    }

    @Test func checkDestinationGoldens() throws {
        let request = Envelope.request(id: 2, .hostCheckDestination(HostDestinationParams(parent: "~/Code", name: "app", opened: "/h")))
        let requestJSON = #"{"id":2,"method":"host.checkDestination","params":{"name":"app","opened":"/h","parent":"~/Code"},"type":"req"}"#
        #expect(String(decoding: try PercolatorJSON.encoder().encode(request), as: UTF8.self) == requestJSON)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(requestJSON.utf8)) == request)
        let answer = Envelope.response(id: 2, .hostDestination(HostDestination(
            path: "/h/Code/app", parent: "/h/Code", home: "/h", state: .newFolder, createsParent: true)))
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(answer)) == answer)
        #expect(ProtocolFeature.all.first { $0.method == "host.checkDestination" }?.since == 269)
    }

    @Test func repositoriesGoldens() throws {
        let request = Envelope.request(id: 3, .hostRepositories(HostRepositoriesParams(path: "~/shop", opened: "/h")))
        let requestJSON = #"{"id":3,"method":"host.repositories","params":{"opened":"/h","path":"~/shop"},"type":"req"}"#
        #expect(String(decoding: try PercolatorJSON.encoder().encode(request), as: UTF8.self) == requestJSON)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(requestJSON.utf8)) == request)
        let answer = Envelope.response(id: 3, .hostRepositories(HostRepositories(path: "/h/shop", names: ["api", "web"], isPartial: true)))
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(answer)) == answer)
        #expect(ProtocolFeature.all.first { $0.method == "host.repositories" }?.since == 278)
    }

    @Test func anUnknownDestinationStateIsRefused() throws {
        let json = #"{"path":"/a/b","parent":"/a","home":"/h","state":"later","createsParent":false}"#
        let destination = try PercolatorJSON.decoder().decode(HostDestination.self, from: Data(json.utf8))
        #expect(destination.state == .unknown)
        #expect(!destination.isAvailable)
    }

    @Test func theRiskIsOnTheWire() throws {
        let entry = HostEntry(name: "Desktop", risk: .iCloud)
        let json = #"{"hasConfig":false,"isRepo":false,"name":"Desktop","risk":"iCloud","unreadable":false}"#
        #expect(String(decoding: try PercolatorJSON.encoder().encode(entry), as: UTF8.self) == json)
        #expect(FolderRisk.allCases.map(\.rawValue) == ["home", "aboveHome", "iCloud", "unknown"])
    }

    @Test func aNewerDaemonsRiskReadsUnknownAndAnOlderDaemonsNone() throws {
        func entry(_ risk: String) throws -> HostEntry {
            let json = #"{"name":"x","isRepo":false,"hasConfig":false,"unreadable":false\#(risk)}"#
            return try PercolatorJSON.decoder().decode(HostEntry.self, from: Data(json.utf8))
        }
        #expect(try entry(#","risk":"later""#).risk == .unknown)
        #expect(try entry("").risk == nil)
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
