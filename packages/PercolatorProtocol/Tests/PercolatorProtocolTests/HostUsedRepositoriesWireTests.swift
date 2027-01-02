import Foundation
import Testing
@testable import PercolatorProtocol

/// The repositories used with an agent (#1728).
@Suite(.timeLimit(.minutes(1))) struct HostUsedRepositoriesWireTests {
    @Test func goldens() throws {
        let request = Envelope.request(id: 3, .hostUsedRepositories(HostUsedRepositoriesParams(includesGuarded: true)))
        let json = #"{"id":3,"method":"host.usedRepositories","params":{"includesGuarded":true},"type":"req"}"#
        #expect(String(decoding: try PercolatorJSON.encoder().encode(request), as: UTF8.self) == json)
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(json.utf8)) == request)
        let bare = #"{"id":3,"method":"host.usedRepositories","params":{},"type":"req"}"#
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: Data(bare.utf8))
            == .request(id: 3, .hostUsedRepositories(HostUsedRepositoriesParams())))

        let day = Date(timeIntervalSince1970: 86_400)
        let found = HostUsedRepositories(home: "/h", repositories: [UsedRepository(path: "/h/app", uses: [
            UsedRepository.Use(provider: .codex, conversations: 12, lastUsed: day),
            UsedRepository.Use(provider: .claude, conversations: 2, lastUsed: Date(timeIntervalSince1970: 0)),
        ], risk: .iCloud)], unchecked: true)
        let answer = Envelope.response(id: 3, .hostUsedRepositories(found))
        #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: PercolatorJSON.encoder().encode(answer)) == answer)
        #expect(ProtocolFeature.all.first { $0.method == "host.usedRepositories" }?.since == 280)
    }

    @Test func aRepositoryAddsItsUsesUp() {
        let repository = UsedRepository(path: "/h/app", uses: [
            UsedRepository.Use(provider: .claude, conversations: 2, lastUsed: Date(timeIntervalSince1970: 5)),
            UsedRepository.Use(provider: .codex, conversations: 3, lastUsed: Date(timeIntervalSince1970: 9)),
        ])
        #expect(repository.name == "app" && repository.conversations == 5)
        #expect(repository.lastUsed == Date(timeIntervalSince1970: 9))
        #expect(UsedRepository(path: "/", uses: []).name == "/")
    }

    /// A malformed entry is dropped, and an unknown risk never loses its repository.
    @Test func decodesWhatItCan() throws {
        let json = #"""
        {"home":"/h","repositories":[{"path":1},{"path":"/h/a","risk":"volcano","uses":[]}],"unchecked":"maybe"}
        """#
        let found = try PercolatorJSON.decoder().decode(HostUsedRepositories.self, from: Data(json.utf8))
        #expect(found == HostUsedRepositories(home: "/h", repositories: [UsedRepository(path: "/h/a", uses: [], risk: .unknown)]))
    }
}
