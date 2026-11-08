import Foundation
import Testing
@testable import PercolatorClient

/// Edge paths of `HostRegistry`: unreadable and partly bad files, failed saves, read-only mode, input validation.
@MainActor @Suite(.timeLimit(.minutes(1))) struct HostRegistryRobustnessTests {
    private let url = URL(string: "wss://mac.example.com/percolator")!
    private let key = Data(repeating: 7, count: 32).base64EncodedString()

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "percolator-hosts-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func make(_ directory: URL, secrets: any SecretStore = InMemorySecretStore()) -> HostRegistry {
        HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
    }

    private func cleanup(_ directory: URL) {
        _ = try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try? FileManager.default.removeItem(at: directory)
    }

    private func writeFile(_ directory: URL, _ json: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: directory.appending(path: "hosts.json"))
    }

    // MARK: Load

    @Test func unreadableFileIsReadOnlyAndUntouched() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let json = #"{"version":1,"hosts":[{"id":"h-00000001","name":"A","url":"ws://a:1"}]}"#
        try writeFile(directory, json)
        let file = directory.appending(path: "hosts.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let registry = make(directory)
        #expect(registry.hosts.isEmpty)
        #expect(registry.loadProblem == .unreadable)
        #expect(throws: HostRegistryError.readOnly) { try registry.add(name: "B", url: url) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self) == json)
    }

    @Test func oneMalformedEntryDoesNotDiscardTheRest() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        try writeFile(directory, #"{"version":1,"hosts":[{"id":"h-00000001","name":"Good","url":"ws://a:1"},{"id":5},"junk"]}"#)
        let registry = make(directory)
        #expect(registry.hosts.map(\.name) == ["Good"])
        #expect(registry.loadProblem == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["hosts.json"])
    }

    @Test func droppedEntriesSurviveASaveVerbatim() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        try writeFile(directory, """
        {"version":1,"hosts":[
        {"id":"h-00000001","name":"Good","url":"ws://a:1"},
        {"id":"h-00000002","name":"Http","url":"http://d:1","extra":[1,2]},
        {"id":"h-00000003","name":"Dup","url":"ws://a:1"},
        {"id":9}]}
        """)
        let secrets = InMemorySecretStore()
        try secrets.set(Data("s".utf8), for: "headers.h-00000002")
        let registry = make(directory, secrets: secrets)
        #expect(registry.hosts.map(\.name) == ["Good"])
        let added = try registry.add(name: "New", url: URL(string: "ws://n:1")!)
        #expect(!["h-00000002", "h-00000003"].contains(added.id))
        try registry.rename("h-00000001", name: "Renamed")

        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: directory.appending(path: "hosts.json"))) as? [String: Any])
        let entries = try #require(root["hosts"] as? [[String: Any]])
        #expect(entries.count == 5)
        let http = try #require(entries.first { ($0["id"] as? String) == "h-00000002" })
        #expect(http["url"] as? String == "http://d:1")
        #expect(http["extra"] as? [Int] == [1, 2])
        #expect(entries.contains { ($0["id"] as? Int) == 9 })
        #expect(try secrets.get("headers.h-00000002") == Data("s".utf8))
        #expect(make(directory, secrets: secrets).hosts.map(\.name) == ["Renamed", "New"])
    }

    @Test func corruptAsideNamesDoNotCollide() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        try writeFile(directory, "garbage")
        _ = make(directory)
        try Data("garbage".utf8).write(to: directory.appending(path: "hosts.json"))
        _ = make(directory)
        let asides = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("hosts.json.corrupt-") }
        #expect(asides.count == 2)
    }

    @Test func hostsFileWithoutHostsArrayIsCorrupt() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        try writeFile(directory, #"{"version":1}"#)
        #expect(make(directory).loadProblem == .corrupt)
    }

    @Test func registryCreatesItsDirectoryOwnerOnly() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        _ = try make(directory).add(name: "A", url: url)
        let mode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }

    // MARK: Failing saves and secrets

    @Test func failedSaveRollsBackEveryMutator() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let secrets = InMemorySecretStore()
        let registry = make(directory, secrets: secrets)
        let a = try registry.add(name: "A", url: url, headers: ["k": "v"])
        let b = try registry.add(name: "B", url: URL(string: "ws://b:1")!)
        let before = registry.hosts
        // A directory that can't take the temp file makes every save fail.
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)

        #expect(throws: (any Error).self) { try registry.rename(a.id, name: "X") }
        #expect(throws: (any Error).self) { try registry.updateURL(a.id, url: URL(string: "ws://x:1")!) }
        #expect(throws: (any Error).self) { try registry.pin(a.id, key: key) }
        #expect(throws: (any Error).self) { try registry.trust(b.id, newKey: key) }
        #expect(throws: (any Error).self) { try registry.remove(a.id) }
        #expect(registry.hosts == before)
        #expect(try secrets.get("headers.\(a.id)") != nil)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        #expect(make(directory, secrets: secrets).hosts == before)
    }

    @Test func removeWhenSecretDeleteFailsStillForgetsTheHost() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let secrets = DeleteFailingSecretStore()
        let registry = make(directory, secrets: secrets)
        let host = try registry.add(name: "A", url: url, headers: ["k": "v"])
        #expect(throws: DeleteFailingSecretStore.Failure.self) { try registry.remove(host.id) }
        #expect(registry.hosts.isEmpty)
        #expect(make(directory, secrets: secrets).hosts.isEmpty)
    }

    @Test func missingHeaderSecretIsAnError() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let secrets = InMemorySecretStore()
        let registry = make(directory, secrets: secrets)
        let host = try registry.add(name: "A", url: url, headers: ["k": "v"])
        try secrets.delete("headers.\(host.id)")
        #expect(throws: HostRegistryError.missingSecret) { _ = try registry.headers(for: host.id) }
    }

    @Test func readOnlyBlocksEveryMutator() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let json = #"{"version":99,"hosts":[{"id":"h-00000001","name":"N","url":"ws://a:1"}]}"#
        try writeFile(directory, json)
        let registry = make(directory)
        #expect(throws: HostRegistryError.readOnly) { try registry.add(name: "A", url: url) }
        #expect(throws: HostRegistryError.readOnly) { try registry.rename("h-00000001", name: "A") }
        #expect(throws: HostRegistryError.readOnly) { try registry.updateURL("h-00000001", url: url) }
        #expect(throws: HostRegistryError.readOnly) { try registry.remove("h-00000001") }
        #expect(throws: HostRegistryError.readOnly) { try registry.pin("h-00000001", key: key) }
        #expect(throws: HostRegistryError.readOnly) { try registry.trust("h-00000001", newKey: key) }
        #expect(String(decoding: try Data(contentsOf: directory.appending(path: "hosts.json")), as: UTF8.self) == json)
    }

    // MARK: Validation

    @Test func rejectsUserinfoQueryAndFragment() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let registry = make(directory)
        for bad in ["wss://user:pw@a.example.com", "wss://user@a.example.com", "wss://a.example.com/?token=1", "wss://a.example.com/#frag"] {
            #expect(throws: HostRegistryError.invalidURL, "\(bad)") { try registry.add(name: "A", url: URL(string: bad)!) }
        }
        let host = try registry.add(name: "A", url: url)
        #expect(throws: HostRegistryError.invalidURL) { try registry.updateURL(host.id, url: URL(string: "wss://u:p@x.example.com")!) }
    }

    @Test func rejectsBadHeaders() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let secrets = InMemorySecretStore()
        let registry = make(directory, secrets: secrets)
        for bad in [["": "v"], ["a\r\nb": "v"], ["a": "v\nInjected: 1"], ["a": "v\r"], ["a b": "v"]] {
            #expect(throws: HostRegistryError.invalidHeader, "\(bad)") { try registry.add(name: "A", url: url, headers: bad) }
        }
        #expect(registry.hosts.isEmpty)
        #expect(secrets.accounts.isEmpty)
    }

    @Test func defaultPortsCountAsTheSameURL() throws {
        let directory = makeDirectory()
        defer { cleanup(directory) }
        let registry = make(directory)
        _ = try registry.add(name: "A", url: URL(string: "wss://a.example.com")!)
        _ = try registry.add(name: "B", url: URL(string: "ws://b.example.com")!)
        #expect(throws: HostRegistryError.duplicateURL) { try registry.add(name: "C", url: URL(string: "wss://a.example.com:443/")!) }
        #expect(throws: HostRegistryError.duplicateURL) { try registry.add(name: "C", url: URL(string: "ws://b.example.com:80")!) }
        _ = try registry.add(name: "D", url: URL(string: "wss://a.example.com:80")!) // not a default for wss
        _ = try registry.add(name: "E", url: URL(string: "ws://b.example.com:443")!)
    }

    // MARK: HostRef

    @Test func hostRefDictionaryEncodesAsObject() throws {
        let value: [HostRef: Int] = [.local: 1, .remote("h-00000001"): 2]
        let data = try JSONEncoder().encode(value)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Int])
        #expect(object == ["local": 1, "remote:h-00000001": 2])
        #expect(try JSONDecoder().decode([HostRef: Int].self, from: data) == value)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([HostRef: Int].self, from: Data(#"{"bogus":1}"#.utf8)) }
    }
}

/// Wraps an in-memory store; deleting always fails.
final class DeleteFailingSecretStore: SecretStore {
    struct Failure: Error {}
    private let inner = InMemorySecretStore()
    func get(_ account: String) throws -> Data? { try inner.get(account) }
    func set(_ data: Data, for account: String) throws { try inner.set(data, for: account) }
    func setIfAbsent(_ data: Data, for account: String) throws -> Bool { try inner.setIfAbsent(data, for: account) }
    func delete(_ account: String) throws { throw Failure() }
}
