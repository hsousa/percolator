import Foundation
import Testing
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostRegistryTests {
    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "percolator-hosts-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func make(_ directory: URL, secrets: InMemorySecretStore = InMemorySecretStore()) -> HostRegistry {
        HostRegistry(file: directory.appending(path: "hosts.json"), secrets: secrets)
    }

    private let url = URL(string: "wss://mac.example.com/percolator")!
    private let key = Data(repeating: 7, count: 32).base64EncodedString()
    private let otherKey = Data(repeating: 9, count: 32).base64EncodedString()

    @Test func hostRefStringForm() throws {
        #expect(HostRef.local.rawValue == "local")
        #expect(HostRef.remote("h-0a1b2c3d").rawValue == "remote:h-0a1b2c3d")
        #expect(HostRef(rawValue: "local") == .local)
        #expect(HostRef(rawValue: "remote:h-0a1b2c3d") == .remote("h-0a1b2c3d"))
        #expect(HostRef(rawValue: "remote:") == nil)
        #expect(HostRef(rawValue: "other") == nil)
        let data = try JSONEncoder().encode([HostRef.local, .remote("h-1")])
        #expect(String(decoding: data, as: UTF8.self) == "[\"local\",\"remote:h-1\"]")
        #expect(try JSONDecoder().decode([HostRef].self, from: data) == [.local, .remote("h-1")])
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(HostRef.self, from: Data("\"bogus\"".utf8)) }
    }

    @Test func roundTripAcrossLoads() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let registry = make(directory, secrets: secrets)
        let host = try registry.add(name: "  Studio ", url: url, headers: ["CF-Access-Client-Id": "abc"])
        try registry.pin(host.id, key: key)
        #expect(host.name == "Studio")
        #expect(host.hasHeaderSecrets)
        #expect(host.id.hasPrefix("h-") && host.id.count == 10)
        #expect(host.id.dropFirst(2).allSatisfy { $0.isHexDigit })

        let reloaded = make(directory, secrets: secrets)
        #expect(reloaded.hosts == [RemoteHost(id: host.id, name: "Studio", url: url, pinnedHostKey: key, hasHeaderSecrets: true)])
        #expect(try reloaded.headers(for: host.id) == ["CF-Access-Client-Id": "abc"])
        #expect(reloaded.loadProblem == nil)
    }

    @Test func missingFileIsEmpty() {
        let directory = makeDirectory()
        #expect(make(directory).hosts.isEmpty)
    }

    @Test func fileIsOwnerOnly() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        _ = try registry.add(name: "A", url: url)
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.appending(path: "hosts.json").path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["hosts.json"])
    }

    @Test func olderFileWithoutOptionalFieldsLoads() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = #"{"version":1,"hosts":[{"id":"h-00000001","name":"Old","url":"ws://10.0.0.2:7000"}],"futureField":1}"#
        try Data(json.utf8).write(to: directory.appending(path: "hosts.json"))
        let registry = make(directory)
        #expect(registry.hosts.map(\.name) == ["Old"])
        #expect(registry.hosts[0].pinnedHostKey == nil)
        #expect(registry.hosts[0].hasHeaderSecrets == false)
    }

    @Test func unsafeOrDuplicateEntriesAreDropped() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = """
        {"version":1,"hosts":[
        {"id":"../evil","name":"Bad","url":"ws://a:1"},
        {"id":"h-00000001","name":"Good","url":"ws://b:1"},
        {"id":"h-00000001","name":"Dup","url":"ws://c:1"},
        {"id":"h-00000002","name":"Http","url":"http://d:1"}]}
        """
        try Data(json.utf8).write(to: directory.appending(path: "hosts.json"))
        #expect(make(directory).hosts.map(\.name) == ["Good"])
    }

    @Test func newerFileIsKeptAndRegistryRefusesToWrite() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "hosts.json")
        let json = #"{"version":99,"hosts":[{"id":"h-00000001","name":"New","url":"ws://a:1","extra":true}]}"#
        try Data(json.utf8).write(to: file)
        let registry = make(directory)
        #expect(registry.hosts.isEmpty)
        #expect(registry.loadProblem == .newerVersion(99))
        #expect(throws: HostRegistryError.readOnly) { try registry.add(name: "A", url: url) }
        #expect(String(decoding: try Data(contentsOf: file), as: UTF8.self) == json)
    }

    @Test func corruptFileIsMovedAside() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appending(path: "hosts.json"))
        let registry = make(directory)
        #expect(registry.hosts.isEmpty)
        #expect(registry.loadProblem == .corrupt)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names.count == 1 && names[0].hasPrefix("hosts.json.corrupt-"))
        // Usable afterwards.
        _ = try registry.add(name: "A", url: url)
        #expect(make(directory).hosts.count == 1)
    }

    @Test func addValidation() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        #expect(throws: HostRegistryError.invalidURL) { try registry.add(name: "A", url: URL(string: "http://a.example.com")!) }
        #expect(throws: HostRegistryError.invalidURL) { try registry.add(name: "A", url: URL(string: "ftp://a.example.com")!) }
        #expect(throws: HostRegistryError.invalidURL) { try registry.add(name: "A", url: URL(string: "ws://")!) }
        #expect(throws: HostRegistryError.invalidName) { try registry.add(name: " \n ", url: url) }
        _ = try registry.add(name: "A", url: url)
        #expect(throws: HostRegistryError.duplicateURL) { try registry.add(name: "B", url: url) }
        #expect(throws: HostRegistryError.duplicateURL) {
            try registry.add(name: "B", url: URL(string: "WSS://MAC.example.com/percolator/")!)
        }
        _ = try registry.add(name: "B", url: URL(string: "ws://mac.example.com/percolator")!)
        #expect(registry.hosts.count == 2)
    }

    @Test func failedSaveRollsBackHostAndSecrets() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // The registry's "file" is a directory, so the rename over it fails.
        try FileManager.default.createDirectory(at: directory.appending(path: "hosts.json"), withIntermediateDirectories: true)
        let secrets = InMemorySecretStore()
        let registry = make(directory, secrets: secrets)
        #expect(throws: (any Error).self) { try registry.add(name: "A", url: url, headers: ["k": "v"]) }
        #expect(registry.hosts.isEmpty)
        #expect(secrets.accounts.isEmpty)
    }

    @Test func renameAndUpdateURL() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let a = try registry.add(name: "A", url: url)
        let b = try registry.add(name: "B", url: URL(string: "ws://b.example.com:1")!)
        try registry.rename(a.id, name: " Alpha ")
        #expect(throws: HostRegistryError.invalidName) { try registry.rename(a.id, name: "") }
        #expect(throws: HostRegistryError.duplicateURL) { try registry.updateURL(b.id, url: url) }
        #expect(throws: HostRegistryError.invalidURL) { try registry.updateURL(b.id, url: URL(string: "https://x")!) }
        try registry.updateURL(a.id, url: url) // unchanged is not a duplicate of itself
        try registry.updateURL(b.id, url: URL(string: "wss://c.example.com")!)
        let reloaded = make(directory)
        #expect(reloaded.hosts.map(\.name) == ["Alpha", "B"])
        #expect(reloaded.hosts[1].url.absoluteString == "wss://c.example.com")
    }

    @Test func removeDeletesSecretsAndForgetsHost() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let registry = make(directory, secrets: secrets)
        let a = try registry.add(name: "A", url: url, headers: ["k": "v"])
        let b = try registry.add(name: "B", url: URL(string: "ws://b:1")!, headers: ["x": "y"])
        try registry.remove(a.id)
        #expect(registry.hosts.map(\.id) == [b.id])
        #expect(try secrets.get("headers.\(a.id)") == nil)
        #expect(try secrets.get("headers.\(b.id)") != nil)
        #expect(make(directory, secrets: secrets).hosts.map(\.id) == [b.id])
        #expect(throws: HostRegistryError.unknownHost) { try registry.remove(a.id) }
        #expect(throws: HostRegistryError.unknownHost) { _ = try registry.headers(for: a.id) }
    }

    @Test func hostWithoutHeadersHasNoSecret() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let registry = make(directory, secrets: secrets)
        let host = try registry.add(name: "A", url: url, headers: [:])
        #expect(!host.hasHeaderSecrets)
        #expect(try registry.headers(for: host.id).isEmpty)
        #expect(secrets.accounts.isEmpty)
    }

    @Test func corruptHeaderSecretThrows() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = InMemorySecretStore()
        let registry = make(directory, secrets: secrets)
        let host = try registry.add(name: "A", url: url, headers: ["k": "v"])
        try secrets.set(Data("nope".utf8), for: "headers.\(host.id)")
        #expect(throws: (any Error).self) { _ = try registry.headers(for: host.id) }
    }

    @Test func pinOnlyWhenUnpinnedTrustReplaces() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let host = try registry.add(name: "A", url: url)
        try registry.pin(host.id, key: key)
        #expect(throws: HostRegistryError.alreadyPinned) { try registry.pin(host.id, key: otherKey) }
        #expect(registry.hosts[0].pinnedHostKey == key)
        try registry.trust(host.id, newKey: otherKey)
        #expect(make(directory).hosts[0].pinnedHostKey == otherKey)
        // Trust also works on an unpinned host.
        let second = try registry.add(name: "B", url: URL(string: "ws://b:1")!)
        try registry.trust(second.id, newKey: key)
        #expect(registry.hosts[1].pinnedHostKey == key)
    }

    @Test func invalidKeysAndUnknownIDsThrow() throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = make(directory)
        let host = try registry.add(name: "A", url: url)
        #expect(throws: HostRegistryError.invalidKey) { try registry.pin(host.id, key: "not base64!") }
        #expect(throws: HostRegistryError.invalidKey) { try registry.pin(host.id, key: Data(count: 31).base64EncodedString()) }
        #expect(throws: HostRegistryError.invalidKey) { try registry.trust(host.id, newKey: "") }
        #expect(registry.hosts[0].pinnedHostKey == nil)
        #expect(throws: HostRegistryError.unknownHost) { try registry.pin("h-ffffffff", key: key) }
        #expect(throws: HostRegistryError.unknownHost) { try registry.trust("h-ffffffff", newKey: key) }
        #expect(throws: HostRegistryError.unknownHost) { try registry.rename("h-ffffffff", name: "x") }
        #expect(throws: HostRegistryError.unknownHost) { try registry.updateURL("h-ffffffff", url: url) }
    }
}
