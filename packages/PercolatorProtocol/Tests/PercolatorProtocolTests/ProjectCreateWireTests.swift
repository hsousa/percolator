import Foundation
import Testing
@testable import PercolatorProtocol

/// 277 (#368): `project.create` and `gitIdentityMissing`.
@Suite(.timeLimit(.minutes(1))) struct ProjectCreateWireTests {
    @Test func golden() throws {
        let params = ProjectCreateParams(name: "Moon Garden", parent: "~/Code", git: false, space: SpaceID(host: HostID(rawValue: "mac"), local: "s"))
        let envelope = Envelope.request(id: 1, .projectCreate(params))
        let json = #"{"id":1,"method":"project.create","params":{"git":false,"name":"Moon Garden","parent":"~/Code","space":"mac:s"},"type":"req"}"#
        #expect(String(decoding: try PercolatorJSON.encoder().encode(envelope), as: UTF8.self) == json)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == envelope)
        #expect(ProtocolFeature.all.first { $0.method == "project.create" }?.since == 277)
    }

    @Test func gitIsOnUnlessSaidAndABadSpaceIsNone() throws {
        let decoder = PercolatorJSON.decoder()
        let params = try decoder.decode(ProjectCreateParams.self, from: Data(#"{"name":"n","parent":"/p","space":7}"#.utf8))
        #expect(params == ProjectCreateParams(name: "n", parent: "/p"))
        #expect(throws: (any Error).self) {
            try decoder.decode(ProjectCreateParams.self, from: Data(#"{"name":"n","parent":"/p","git":"no"}"#.utf8))
        }
    }
}
