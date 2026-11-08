import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct IDsTests {
    @Test func descriptionJoinsHostAndLocal() {
        let id = ProjectID(host: HostID(rawValue: "studio"), local: "p1")
        #expect(id.description == "studio:p1")
    }

    @Test func parsesFromString() {
        let id = SessionID(string: "air:abc-123")
        #expect(id?.host == HostID(rawValue: "air"))
        #expect(id?.local == "abc-123")
    }

    @Test(arguments: ["", "nohost", ":local", "host:"])
    func rejectsMalformedStrings(_ string: String) {
        #expect(SessionID(string: string) == nil)
    }

    @Test func generatesLowercaseUUIDLocalByDefault() {
        let id = AgentID(host: HostID(rawValue: "studio"))
        #expect(UUID(uuidString: id.local) != nil)
        #expect(id.local == id.local.lowercased())
    }

    @Test func encodesAsSingleString() throws {
        let id = ProjectID(host: HostID(rawValue: "studio"), local: "p1")
        let data = try PercolatorJSON.encoder().encode([id])
        #expect(String(decoding: data, as: UTF8.self) == #"["studio:p1"]"#)
        #expect(try PercolatorJSON.decoder().decode([ProjectID].self, from: data) == [id])
    }

    @Test func decodingMalformedStringThrows() {
        let data = Data(#"["broken"]"#.utf8)
        #expect(throws: DecodingError.self) {
            try PercolatorJSON.decoder().decode([ProjectID].self, from: data)
        }
    }
}
